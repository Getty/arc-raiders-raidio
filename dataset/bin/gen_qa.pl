#!/usr/bin/env perl
# Generate grounded QA from one source file via MiniMax (Langertha). Thin wrapper
# over ARCQA. Emits JSONL to STDOUT. Run under `timeout N` for a hard per-call cap.
# Usage: gen_qa.pl <source.md> <tier A|B|C>
use strict;
use warnings;
use v5.36;
use lib 'dataset/bin';
use lib '/storage/raid/home/getty/dev/perl/langertha/lib';
use ARCQA qw( clean_source build_engine generate );
use JSON::MaybeXS qw( encode_json );

my ($file, $tier) = @ARGV;
die "usage: gen_qa.pl <source.md> <tier>\n" unless $file && $tier;

my ($title, $url, $text) = clean_source($file);
if (length $text < 120) { warn "[skip] $file: too little text\n"; exit 0; }

my $rows = eval { generate(build_engine(), $title, $url, $text, $tier) };
if ($@)        { warn "[fail] $file: $@";        exit 2; }
if (!@$rows)   { warn "[empty] $file\n";         exit 0; }

print encode_json($_), "\n" for @$rows;
warn "[ok] $file: " . scalar(@$rows) . " QA pairs\n";
