#!/usr/bin/env perl
# Build a unified HYBRID item database for tool-use training:
#   wiki pages (arcraiders.wiki) -> rarity, type, value, weight, stats, SOURCES/DROPS,
#                                   crafting RECIPE, used_in   (the rich relational data)
#   MetaForge cache              -> canonical id slug + clean numeric stat_block overlay
#
# Output: dataset/tooluse/items.hybrid.json  ->  { "items": [ {record}, ... ] }
# record: { id, name, item_type, rarity, value, weight, ammo_type,
#           stats:{damage,fireRate,...}, sources:[...], recipe:{ingredients,requirements},
#           used_in:[...], _src:[...] }
use strict;
use warnings;
use v5.36;
use utf8;
use JSON::MaybeXS qw( encode_json decode_json );
use File::Path qw( make_path );

my $WIKI = 'scraps/arcraiders.wiki/wiki';
my %RARITY = map { $_ => 1 } qw( Common Uncommon Rare Epic Legendary );
# wiki infobox label -> normalized (MetaForge-style) stat key
my %STATKEY = (
  'Damage' => 'damage', 'Fire Rate' => 'fireRate', 'Magazine Size' => 'magazineSize',
  'Range' => 'range', 'Stability' => 'stability', 'Agility' => 'agility',
  'Stealth' => 'stealth', 'Durability' => 'durability', 'Firing Mode' => 'firingMode',
  'ARC Armor Penetration' => 'arcArmorPenetration', 'Headshot Multiplier' => 'headshotMultiplier',
  'Reload Time' => 'reloadTime', 'Effective Range' => 'effectiveRange',
);

sub clean {
  my $c = shift // '';
  $c =~ s/\.mw-parser-output.*$//s;
  $c =~ s/!\[\]\([^)]*\)//g;
  $c =~ s/\[([^\]]*)\]\([^)]*\)/$1/g;
  $c =~ s/\*\*//g;
  $c =~ s/\s+/ /g; $c =~ s/^\s+|\s+$//g;
  return $c;
}
sub cells {
  my @c = split /\|/, shift, -1;
  shift @c if @c && $c[0]  =~ /^\s*$/;
  pop   @c if @c && $c[-1] =~ /^\s*$/;
  return map { s/^\s+|\s+$//gr } @c;
}
sub decode_ent {                              # wiki titles carry raw HTML entities
  my $s = shift // '';
  $s =~ s/&#x([0-9a-f]+);/chr hex $1/gei;
  $s =~ s/&#(\d+);/chr $1/ge;
  $s =~ s/&quot;/"/g; $s =~ s/&apos;/'/g; $s =~ s/&lt;/</g; $s =~ s/&gt;/>/g; $s =~ s/&nbsp;/ /g;
  $s =~ s/&amp;/&/g;                          # last, so we don't double-decode
  return $s;
}
sub slug { (my $s = lc shift) =~ s/[^a-z0-9]+/-/g; $s =~ s/^-|-$//g; return $s }
sub num  { my $v = shift; $v =~ s/,//g; return $v =~ /^-?\d+(?:\.\d+)?$/ ? $v + 0 : $v }
sub norm_name { (my $n = lc shift) =~ s/\s+[ivx]+$//; $n =~ s/[^a-z0-9]+/ /g; $n =~ s/^\s+|\s+$//g; return $n }

# ---- parse one wiki page into a structured record (or undef if not item-like) ----
sub parse_wiki {
  my $file = shift;
  open my $fh, '<:encoding(UTF-8)', $file or return undef;
  my $raw = do { local $/; <$fh> }; close $fh;
  my ($url)   = $raw =~ /^source:\s*(\S+)/m;
  my ($title) = $raw =~ /^title:\s*(.+?)\s*$/m;
  return undef unless $title;
  $title = decode_ent($title);
  $raw =~ s/\A---\n.*?\n---\n//s;
  my @lines = split /\n/, $raw;

  my $first_h = $#lines + 1;
  for my $i (0 .. $#lines) { if ($lines[$i] =~ /^##\s/) { $first_h = $i; last } }
  my @ibox = grep { /^\s*\|/ } @lines[0 .. $first_h - 1];

  my %rec = (name => $title, id => slug($title), stats => {}, sources => [], used_in => [], _src => ["wiki:$file"]);

  # rarity + category
  for my $i (0 .. $#ibox) {
    my @c = cells($ibox[$i]); next unless @c;
    my $v = clean($c[0]);
    if ($RARITY{$v}) {
      $rec{rarity} = $v;
      for (my $j = $i - 1; $j >= 0; $j--) {
        my @p = cells($ibox[$j]); next unless @p;
        my $pv = clean($p[0]);
        next if $pv eq '' || $pv eq $title || $pv =~ /^(Can Be Found In|Recycles Into)$/;
        $rec{item_type} = $pv; last;
      }
      last;
    }
  }
  # labeled stat rows + ammo type
  for my $line (@ibox) {
    my @c = cells($line); next unless @c >= 2;
    my $label = clean($c[0]);
    my @vals = grep { length } map { clean($_) } @c[1 .. $#c];
    next unless @vals;
    if ($label eq 'Ammo Type') { $rec{ammo_type} = $vals[0]; next }
    if (my $k = $STATKEY{$label}) {
      $rec{stats}{$k} = @vals > 1 ? join(' / ', @vals) : num($vals[0]);
    }
  }
  # price / weight
  $rec{value}  = num($1) if $raw =~ /([\d,]+(?:\.\d+)?)\.mw-parser-output \.template-price/;
  $rec{weight} = num($1) if $raw =~ /([\d,]+(?:\.\d+)?)\.mw-parser-output \.template-weight/;

  # sections
  my %sec; my $cur;
  for my $line (@lines) {
    if ($line =~ /^##\s+(.+?)\s*$/) { $cur = $1; $sec{$cur} //= []; next }
    push @{ $sec{$cur} }, $line if defined $cur;
  }
  # sources
  if (my $s = $sec{'Sources'}) {
    my @b = grep { /\S/ && /^\s*[*+-]/ } @$s;
    my @m = grep { length && $_ ne 'ARC' } map { my $x = clean($_); $x =~ s/^[*+\-]\s*//; $x } @b;
    $rec{sources} = \@m if @m;
  }
  # recipe (how to craft this)
  for my $head ('Required Materials to Craft', 'Crafting') {
    my $body = $sec{$head} or next;
    my @tl = grep { /^\s*\|/ } @$body; next unless @tl >= 3;
    my @hdr = map { clean($_) } cells($tl[0]); my %col; $col{$hdr[$_]} = $_ for 0 .. $#hdr;
    my ($ii,$ri,$qi) = ($col{Ingredients},$col{Requirements},$col{Result});
    next unless defined $ii && defined $qi;
    for my $r (@tl[2 .. $#tl]) {
      my @c = cells($r);
      my $ing = clean($c[$ii]//''); my $res = clean($c[$qi]//'');
      next unless length $ing && length $res;
      (my $rn = $res) =~ s/^\d+×\s*//; $rn =~ s/\s+[IVX]+$//;
      if ($head eq 'Required Materials to Craft' || $rn =~ /^\Q$title\E/) {
        $rec{recipe} = { ingredients => $ing, requirements => (defined $ri ? clean($c[$ri]//'') : '') };
        last;
      }
    }
    last if $rec{recipe};
  }
  # used_in (this item appears as a crafting ingredient)
  if (my $body = $sec{'Crafting'}) {
    my @tl = grep { /^\s*\|/ } @$body;
    if (@tl >= 3) {
      my @hdr = map { clean($_) } cells($tl[0]); my %col; $col{$hdr[$_]} = $_ for 0 .. $#hdr;
      my ($ii,$qi) = ($col{Ingredients},$col{Result});
      if (defined $ii && defined $qi) {
        my %made;
        for my $r (@tl[2 .. $#tl]) {
          my @c = cells($r); my $ing = clean($c[$ii]//'');
          next unless $ing =~ /\Q$title\E/;
          my $res = clean($c[$qi]//''); $res =~ s/^\d+×\s*//; $res =~ s/\s+[IVX]+$//;
          next unless length $res; next if $res =~ /^\Q$title\E/;
          $made{$res} = 1;
        }
        $rec{used_in} = [ sort keys %made ] if %made;
      }
    }
  }

  # item-like? must have at least rarity, stats, recipe, or value
  return undef unless $rec{rarity} || %{$rec{stats}} || $rec{recipe} || defined $rec{value};
  return \%rec;
}

# ---- load MetaForge items (canonical id + stat_block) ----
# Prefer the full live dump (dataset/bin/fetch_metaforge.pl, 590 items);
# fall back to the paginated on-disk cache (~50 items) if the dump is absent.
sub load_metaforge {
  my $items;
  if (-s 'dataset/tooluse/metaforge_items.json') {
    open my $fh, '<:raw', 'dataset/tooluse/metaforge_items.json' or return {};
    my $d = eval { decode_json(do { local $/; <$fh> }) }; close $fh;
    $items = $d->{items} if ref $d eq 'HASH';
  }
  unless (ref $items eq 'ARRAY') {                         # fallback: response cache
    my $dir = "$ENV{HOME}/.cache/metaforge";
    return {} unless -d $dir;
    opendir my $dh, $dir or return {};
    my @c = sort { -s "$dir/$b" <=> -s "$dir/$a" } grep { /^items_.*\.json$/ } readdir $dh;
    closedir $dh;
    return {} unless @c;
    open my $fh, '<:raw', "$dir/$c[0]" or return {};
    my $d = eval { decode_json(do { local $/; <$fh> }) }; close $fh;
    $items = $d->{data}{data} // $d->{data} // $d;
  }
  return {} unless ref $items eq 'ARRAY';
  my %by; $by{ norm_name($_->{name}) } = $_ for @$items;
  return \%by;
}

# ---- main ----
opendir my $dh, $WIKI or die "no $WIKI: $!";
my @files = sort grep { /\.md$/ } readdir $dh;
closedir $dh;

my $mf = load_metaforge();
my (@items, $overlaid, %used);
for my $f (@files) {
  my $rec = parse_wiki("$WIKI/$f") or next;
  if (my $m = $mf->{ norm_name($rec->{name}) }) {     # MetaForge overlay
    $used{ norm_name($rec->{name}) } = 1;
    $rec->{id} = $m->{id} if $m->{id};                # canonical slug
    $rec->{item_type} ||= $m->{item_type};
    $rec->{rarity}    ||= $m->{rarity};
    $rec->{value}     //= $m->{value};
    $rec->{ammo_type} ||= $m->{ammo_type} if $m->{ammo_type};
    if (ref $m->{stat_block} eq 'HASH') {             # canonical numeric stats win
      for my $k (qw(damage fireRate magazineSize range stability agility stealth weight)) {
        my $v = $m->{stat_block}{$k};
        $rec->{stats}{$k} = $v if defined $v && $v ne '' && $v != 0;
      }
      $rec->{weight} //= $m->{stat_block}{weight} if $m->{stat_block}{weight};
    }
    push @{ $rec->{_src} }, "metaforge:$m->{id}";
    $overlaid++;
  }
  delete $rec->{stats} unless %{ $rec->{stats} };
  push @items, $rec;
}

# MetaForge-only items (no wiki page): add them too, built from the API fields,
# so the DB is the UNION. They lack wiki sources/recipes but carry stats/value/type.
my $mfonly = 0;
for my $nk (sort keys %$mf) {
  next if $used{$nk};
  my $m = $mf->{$nk};
  next unless $m->{name};
  my %rec = (id => ($m->{id} // slug($m->{name})), name => $m->{name},
             item_type => $m->{item_type}, rarity => $m->{rarity}, value => $m->{value},
             stats => {}, sources => [], used_in => [], _src => ["metaforge:".($m->{id}//'')]);
  $rec{ammo_type} = $m->{ammo_type} if $m->{ammo_type};
  if (ref $m->{stat_block} eq 'HASH') {
    for my $k (qw(damage fireRate magazineSize range stability agility stealth weight)) {
      my $v = $m->{stat_block}{$k};
      $rec{stats}{$k} = $v if defined $v && $v ne '' && $v != 0;
    }
    $rec{weight} //= $m->{stat_block}{weight} if $m->{stat_block}{weight};
  }
  delete $rec{stats} unless %{ $rec{stats} };
  push @items, \%rec; $mfonly++;
}

make_path('dataset/tooluse');
open my $w, '>:raw', 'dataset/tooluse/items.hybrid.json' or die $!;
print $w JSON::MaybeXS->new(canonical => 1, utf8 => 1, pretty => 1)->encode({ items => \@items });
close $w;

# summary
my ($ws,$wr,$wst,$wv) = (0,0,0,0);
for (@items) { $ws++ if @{$_->{sources}}; $wr++ if $_->{recipe}; $wst++ if $_->{stats}; $wv++ if defined $_->{value} }
printf "DONE: %d items -> dataset/tooluse/items.hybrid.json\n", scalar @items;
printf "  with: sources=%d recipe=%d stats=%d value=%d | MetaForge-overlaid=%d metaforge-only=%d\n",
  $ws,$wr,$wst,$wv,$overlaid,$mfonly;
