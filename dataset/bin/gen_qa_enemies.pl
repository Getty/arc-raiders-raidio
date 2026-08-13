#!/usr/bin/env perl
# Deterministic QA generator for ARC enemy pages (the boss/enemy pages MiniMax keeps
# timing out on -- big Loot tables make the reasoning model run away). Enemy pages have:
#   - an infobox of clean | Label | Value | rows (Armor, Weakness, Health, XP Gained, ...)
#   - a ## Loot section: each real drop appears as image-link AND text-link (target URL
#     occurs >=2x); prose mentions occur once -> frequency >=2 isolates the actual drops
#   - a ## Codex entry: lore text
# Emits the same JSONL schema as ARCQA (gen:"rule", confidence 1.0). Skips pages that
# lack enemy structure.
#
# Usage: gen_qa_enemies.pl <listfile>            # write dataset/raw/<page>.qa.jsonl
#        gen_qa_enemies.pl -1 <file.md>          # dry-run to STDOUT
use strict;
use warnings;
use v5.36;
use utf8;
use lib 'dataset/bin';
use ARCQA qw( tier_for outpath );
use JSON::MaybeXS qw( encode_json );
use File::Basename qw( dirname );
use File::Path qw( make_path );

# infobox label -> question phrasing (%s = enemy name)
my %FIELD = (
  'Armor'           => 'What type of armor does the %s have?',
  'Primary Attack'  => 'What is the primary attack of the %s?',
  'Secondary Attack'=> 'What is the secondary attack of the %s?',
  'Weakness'        => 'What is the weakness of the %s?',
  'Health'          => 'How much health does the %s have?',
  'XP Gained'       => 'How much XP do you get from the %s?',
  'Abilities'       => 'What abilities does the %s have?',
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

sub extract {
  my $file = shift;
  open my $fh, '<:encoding(UTF-8)', $file or die "open $file: $!";
  my $raw = do { local $/; <$fh> }; close $fh;
  my ($url)   = $raw =~ /^source:\s*(\S+)/m;
  my ($title) = $raw =~ /^title:\s*(.+?)\s*$/m;
  return () unless $title;
  $raw =~ s/\A---\n.*?\n---\n//s;
  my @lines = split /\n/, $raw;
  my $tier  = tier_for($file);

  # sections
  my $first_h = $#lines + 1;
  for my $i (0 .. $#lines) { if ($lines[$i] =~ /^##\s/) { $first_h = $i; last } }
  my @ibox = grep { /^\s*\|/ } @lines[0 .. $first_h - 1];
  my %sec; my $cur;
  for my $line (@lines) {
    if ($line =~ /^##\s+(.+?)\s*$/) { $cur = $1; $sec{$cur} //= []; next }
    push @{ $sec{$cur} }, $line if defined $cur;
  }

  my @rows; my $n = 0; my %seen;
  (my $slug = lc $title) =~ s/[^a-z0-9]+/-/g; $slug =~ s/^-|-$//g; $slug ||= 'enemy';
  my $add = sub {
    my ($q, $a, $type, $ev, $vol) = @_;
    return unless defined $a && length $a; return if $seen{lc $q}++;
    $n++;
    push @rows, { id=>sprintf('%s-e%03d',$slug,$n), question=>$q, answer=>$a, qa_type=>$type,
      source_tier=>$tier, source_url=>$url//'', evidence=>$ev,
      as_of=>($vol?'2026-06-14':undef), confidence=>1.0, gen=>'rule' };
  };

  # --- infobox stat rows ---
  my $is_enemy = 0;
  for my $line (@ibox) {
    my @c = cells($line); next unless @c >= 2;
    my $label = clean($c[0]);
    next unless $FIELD{$label};
    my @vals = grep { length } map { clean($_) } @c[1 .. $#c];
    next unless @vals;
    my $val = join ' ', @vals;
    $is_enemy = 1;
    (my $clean_val = $val) =~ s/\s+/ /g;
    my $a = $label eq 'Health'    ? "The $title has $clean_val health."
          : $label eq 'Armor'     ? "The $title has $clean_val armor."
          : $label eq 'Weakness'  ? "The ${title}'s weakness is $clean_val."
          : $label eq 'XP Gained' ? "You gain the following XP from the $title: $clean_val."
          : $label eq 'Abilities' ? "The ${title}'s abilities are: $clean_val."
          :                         "The ${title}'s " . lc($label) . " is $clean_val.";
    $add->(sprintf($FIELD{$label}, $title), $a, 'mechanic', $line, ($label eq 'Health'?1:0));
  }

  # --- Loot drops: link target appearing >=2x in the Loot section ---
  if (my $loot = $sec{'Loot'}) {
    my $text = join "\n", @$loot;
    $text =~ s/!\[[^\]]*\]\([^)]*\)//g;               # strip image markdown -> leaves [](pageurl) + plain links
    my @drops;
    my %skip = map { $_ => 1 } ('Workshop', 'ARC', 'Raider', 'Explosives Station', 'Workbench',
                                'Medical Lab', 'Utility Station', 'Gear Bench', 'Refiner', 'Anvil');
    while ($text =~ /\[([^\]]+)\]\((https:\/\/arcraiders\.wiki\/wiki\/[^")\s]+)/g) {
      my ($t, $u) = ($1, $2);
      next if $u =~ /\/wiki\/File:/;                   # not a drop
      next if $t =~ /^!/ || !length $t;               # leftover image / empty label
      push @drops, $t unless $skip{$t};
    }
    my %u; @drops = grep { !$u{$_}++ } @drops;
    if (@drops) {
      $is_enemy = 1;
      my $list = join ', ', @drops;
      $add->("What does the $title drop in ARC Raiders?",
             "The $title drops: $list.", 'factual', $list, 0);
      $add->("What loot can you get from the $title?",
             "Salvaging or destroying the $title yields: $list.", 'factual', $list, 0);
    }
  }

  # --- Codex entry: lore ---
  if (my $cx = $sec{'Codex entry'}) {
    my @para = grep { /\S/ && !/^\s*[\|*#]/ && !/^\s*\[?!\[/ } @$cx;
    my $lore = clean(join ' ', @para);
    $lore = substr($lore, 0, 600) if length $lore > 600;
    if (length $lore > 80) {
      $add->("What is the codex/lore description of the $title?", $lore, 'lore', $lore, 0);
    }
  }

  return $is_enemy ? @rows : ();
}

# --- main ---
my @argv = @ARGV;
if (@argv && $argv[0] eq '-1') {
  binmode STDOUT;
  print encode_json($_), "\n" for extract($argv[1] // die "need file\n");
  exit 0;
}
my $listfile = $argv[0] or die "usage: gen_qa_enemies.pl <listfile> | -1 <file.md>\n";
open my $lf, '<:encoding(UTF-8)', $listfile or die $!;
my @files = grep { /\S/ && -f $_ } map { chomp; $_ } <$lf>;
close $lf;

my ($ok, $skip, $qa) = (0,0,0);
for my $file (@files) {
  my $out = outpath($file);
  if (-s $out) { $skip++; next; }
  my @r = eval { extract($file) };
  if ($@) { warn "ERR $file: $@"; next; }
  if (@r < 2) { $skip++; printf "skip %s (no enemy structure)\n", $file =~ s{.*/}{}r; next; }
  make_path(dirname($out));
  open my $w, '>:raw', "$out.tmp" or do { warn "write $out\n"; next };
  print $w encode_json($_), "\n" for @r;
  close $w; rename "$out.tmp", $out;
  $ok++; $qa += @r;
  printf "ok %-22s %d QA\n", $file =~ s{.*/}{}r, scalar @r;
}
printf "DONE: pages=%d skipped=%d qa=%d\n", $ok, $skip, $qa;
