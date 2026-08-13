#!/usr/bin/env perl
# Merge verified QA into the final dataset, deduped by normalized question.
# Usage: merge_qa.pl [verified_dir]   (default dataset/verified)
# Writes dataset/arc-raiders-qa.jsonl and prints a breakdown.
use strict;
use warnings;
use v5.36;
use JSON::MaybeXS qw( encode_json decode_json );
use File::Find qw( find );

my $dir = $ARGV[0] // 'dataset/verified';
my @files;
find(sub { push @files, $File::Find::name if /\.qa\.jsonl$/ }, $dir) if -d $dir;
die "no verified qa.jsonl in $dir\n" unless @files;

my %best;      # normkey -> row (highest confidence wins)
my %tier; my %type;
my ($seen, $dups) = (0, 0);

for my $file (sort @files) {
  # NB: read as raw bytes -- decode_json (Cpanel::JSON::XS) wants UTF-8 octets, NOT
  # decoded characters. Opening with :encoding(UTF-8) silently breaks lines with
  # non-ASCII (e.g. the "5× Metal Parts" crafting rows) -> they fail decode + vanish.
  open my $fh, '<:raw', $file or next;
  while (my $l = <$fh>) {
    next unless $l =~ /\S/;
    my $row = eval { decode_json($l) } or next;
    $seen++;
    (my $key = lc($row->{question} // '')) =~ s/\s+/ /g;
    $key =~ s/^\s+|\s+$//g;
    next unless length $key;
    if (my $prev = $best{$key}) {
      $dups++;
      $best{$key} = $row if ($row->{confidence} // 0) > ($prev->{confidence} // 0);
    } else {
      $best{$key} = $row;
    }
  }
  close $fh;
}

open my $w, '>:raw', 'dataset/arc-raiders-qa.jsonl' or die $!;  # encode_json = UTF-8 octets
for my $row (sort { ($a->{id}//'') cmp ($b->{id}//'') } values %best) {
  print $w encode_json($row), "\n";
  $tier{ $row->{source_tier} // '?' }++;
  $type{ $row->{qa_type} // '?' }++;
}
close $w;

my $final = scalar keys %best;
say "=== dataset/arc-raiders-qa.jsonl ===";
say "seen=$seen  duplicates_merged=$dups  final=$final";
say "by tier: " . join(', ', map { "$_=$tier{$_}" } sort keys %tier);
say "by type: " . join(', ', map { "$_=$type{$_}" } sort keys %type);
say "(dedup = normalized-question exact match; semantic/embedding dedup can be added later)";
