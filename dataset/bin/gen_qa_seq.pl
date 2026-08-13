#!/usr/bin/env perl
# Sequential, resumable QA runner. Calls gen_qa.pl per file under a HARD `timeout`
# so no single page (runaway generation / throttling) can ever block the run.
# Launch detached via setsid to survive the ~150s background-task limit.
#   gen_qa_seq.pl <listfile> [shard_index] [shard_count]
# env: QA_MODEL, QA_HARD (hard per-call timeout s), QA_PAUSE (s between calls)
use strict;
use warnings;
use v5.36;
use lib 'dataset/bin';
use ARCQA qw( tier_for outpath );
use File::Basename qw( dirname );
use File::Path qw( make_path );
$| = 1;

my ($listfile, $shard, $shards) = @ARGV;
die "usage: gen_qa_seq.pl <listfile> [shard_index] [shard_count]\n" unless $listfile;
$shard //= 0; $shards //= 1;
my $LANG_LIB = '/storage/raid/home/getty/dev/perl/langertha/lib';
my $HARD  = $ENV{QA_HARD}  // 100;
my $pause = $ENV{QA_PAUSE} // 5;

open my $lf, '<:encoding(UTF-8)', $listfile or die "open $listfile: $!";
my @all = grep { /\S/ && -f $_ } map { chomp; $_ } <$lf>;
close $lf;
my @files = @all[ grep { $_ % $shards == $shard } 0 .. $#all ];

my ($ok, $skip, $fail, $qa) = (0, 0, 0, 0);
warn sprintf("[seq %d/%d] %d files, model=%s hard=%ds pause=%ds\n",
  $shard, $shards, scalar @files, $ENV{QA_MODEL} // 'default', $HARD, $pause);

for my $file (@files) {
  my $out = outpath($file);
  if (-s $out) { $skip++; next; }
  my $tier = tier_for($file);
  my $jsonl = qx{timeout $HARD perl -I $LANG_LIB -I dataset/bin dataset/bin/gen_qa.pl \Q$file\E $tier 2>>dataset/raw/_seq_err.log};
  my $rc = $? >> 8;
  my $n  = ($jsonl =~ tr/\n//);
  if ($n > 0) {
    make_path(dirname($out));
    open my $w, '>:encoding(UTF-8)', "$out.tmp" or do { $fail++; next; };
    print $w $jsonl; close $w;
    rename "$out.tmp", $out;
    $ok++; $qa += $n;
    printf "ok %s (%d qa) [ok=%d skip=%d fail=%d qa=%d]\n", $file, $n, $ok, $skip, $fail, $qa;
  } elsif ($rc == 124) {
    $fail++; printf "TIMEOUT %s [fail=%d]\n", $file, $fail;
  } else {
    $skip++; printf "empty %s\n", $file;
  }
  sleep $pause;
}
printf "DONE %d/%d: ok=%d skip=%d fail=%d qa=%d\n", $shard, $shards, $ok, $skip, $fail, $qa;
