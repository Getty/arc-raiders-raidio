#!/usr/bin/env perl
# Batch QA generation over a file list, parallel + resumable.
# Each source file -> dataset/raw/<same-path>.qa.jsonl via gen_qa.pl (MiniMax/Langertha).
# Usage: gen_qa_batch.pl <listfile>
#   env: QA_MODEL (default MiniMax-M3), QA_WORKERS (default 6)
use strict;
use warnings;
use v5.36;
use Parallel::ForkManager;
use File::Basename qw( dirname );
use File::Path qw( make_path );

my ($listfile) = @ARGV or die "usage: gen_qa_batch.pl <listfile>\n";
my $LANGERTHA = '/storage/raid/home/getty/dev/perl/langertha/lib';
my $WORKERS   = $ENV{QA_WORKERS} // 6;
$ENV{QA_MODEL} //= 'MiniMax-M3';

open my $lf, '<:encoding(UTF-8)', $listfile or die "open $listfile: $!";
my @files = grep { /\S/ && -f $_ } map { chomp; $_ } <$lf>;
close $lf;

sub tier_for {
  my $p = shift;
  $p =~ s{^scraps/}{};
  return 'A' if $p =~ m{^(?:en\.wikipedia\.org|arcraiders\.com|store\.steampowered)};
  return 'B' if $p =~ m{^(?:arcraiders\.wiki|arc-raiders\.fandom)} || $p =~ /fextralife/;
  return 'C';
}
sub outpath { my $p = shift; $p =~ s{^scraps/}{}; $p =~ s/\.md$/.qa.jsonl/; return "dataset/raw/$p"; }

my $logdir = 'dataset/raw';
make_path($logdir);
my $log = "$logdir/_gen.log";

my $pm = Parallel::ForkManager->new($WORKERS);
my %stat = (ok => 0, fail => 0, skip => 0, qa => 0);
$pm->run_on_finish(sub {
  my ($pid, $exit, $ident, $sig, $core, $data) = @_;
  return unless $data;
  $stat{$_} += $data->{$_} // 0 for keys %$data;
});

my $todo = grep { !-s outpath($_) } @files;
warn sprintf("[batch] %d files, %d to do, %d already done, model=%s, workers=%d\n",
  scalar @files, $todo, (scalar @files) - $todo, $ENV{QA_MODEL}, $WORKERS);

FILE: for my $file (@files) {
  my $out = outpath($file);
  if (-s $out) { $stat{skip}++; next FILE; }
  $pm->start and next FILE;

  my $tier = tier_for($file);
  make_path(dirname($out));
  my $jsonl = qx{perl -I \Q$LANGERTHA\E dataset/bin/gen_qa.pl \Q$file\E $tier 2>>\Q$log\E};
  my $rc = $? >> 8;
  my $lines = ($jsonl =~ tr/\n//);

  if ($rc == 0 && $lines > 0) {
    open my $w, '>:encoding(UTF-8)', $out or $pm->finish(1, { fail => 1 });
    print $w $jsonl;
    close $w;
    $pm->finish(0, { ok => 1, qa => $lines });
  } else {
    $pm->finish(0, { fail => 1 });   # empty/failed page is not fatal
  }
}
$pm->wait_all_children;

warn sprintf("[batch] DONE ok=%d skip=%d fail=%d  total QA=%d\n",
  @stat{qw(ok skip fail qa)});
open my $w, '>>:encoding(UTF-8)', $log;
print $w sprintf("=== run finished: ok=%d skip=%d fail=%d qa=%d model=%s ===\n",
  @stat{qw(ok skip fail qa)}, $ENV{QA_MODEL});
close $w;
