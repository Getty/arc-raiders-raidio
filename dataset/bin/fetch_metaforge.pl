#!/usr/bin/env perl
# Fetch the FULL MetaForge dataset live (all pages) via WWW::MetaForge and dump the
# raw API hashes to dataset/tooluse/metaforge_*.json. Bypasses the CLI (which has a
# `category` rendering bug) by using the library directly.
use strict;
use warnings;
use v5.36;
use lib '/storage/raid/home/getty/dev/perl/p5-www-metaforge/lib';
use WWW::MetaForge::ArcRaiders;
use JSON::MaybeXS qw( encode_json );
use File::Path qw( make_path );

my $api = WWW::MetaForge::ArcRaiders->new;
make_path('dataset/tooluse');

sub dump_raw {
  my ($label, $objs) = @_;
  my @raw = map { ref($_) && $_->can('_raw') ? $_->_raw : $_ } @$objs;
  open my $w, '>:raw', "dataset/tooluse/metaforge_$label.json" or die $!;
  print $w encode_json({ $label => \@raw });
  close $w;
  printf "  %-8s %d -> dataset/tooluse/metaforge_%s.json\n", $label, scalar(@raw), $label;
}

my $items = $api->items_all;
dump_raw('items', $items);

# quests / traders / arcs are small and useful for future tool specs
for my $kind (qw(quests arcs)) {
  my $m = "${kind}_all";
  my $r = eval { $api->$m };
  dump_raw($kind, $r) if $r && ref $r eq 'ARRAY';
}
my $traders = eval { $api->traders };
dump_raw('traders', $traders) if $traders && ref $traders eq 'ARRAY';

say "DONE";
