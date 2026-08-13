#!/usr/bin/env perl
# Deterministic (rule-based, NO LLM) QA generator for arcraiders.wiki item/weapon/
# material pages. These are table-heavy infobox pages on which the reasoning model
# times out. The structure is regular enough to extract grounded facts directly:
#   - intro sentence ( **X** is a Rare ... )
#   - infobox: weapon class / rarity / labeled stat rows / price+weight (CSS-marked)
#   - ## Sources bullets (where to obtain / which ARC drop it)
#   - crafting tables ( | Ingredients | | Requirements | | Result | )
# Emits the SAME JSONL schema as ARCQA so merge_qa.pl picks it up, plus a "gen":"rule"
# provenance tag and confidence 1.0 (facts are verbatim from source, no hallucination).
#
# Usage:
#   gen_qa_tables.pl <listfile>     # process every page in list lacking a .qa.jsonl
#   gen_qa_tables.pl -1 <file.md>   # single file, print QA to STDOUT (dry-run/debug)
use strict;
use warnings;
use v5.36;
use utf8;                         # the '×' literals in regexes are characters, not bytes
use lib 'dataset/bin';
use ARCQA qw( tier_for outpath );
use JSON::MaybeXS qw( encode_json );
use File::Basename qw( dirname );
use File::Path qw( make_path );

my %RARITY = map { $_ => 1 } qw( Common Uncommon Rare Epic Legendary );
# Infobox stat rows worth turning into QA (label => human phrasing of the question).
my %STAT = (
  'Ammo Type'              => 'ammo type',
  'Magazine Size'          => 'magazine size',
  'Durability'             => 'durability',
  'Firing Mode'            => 'firing mode',
  'ARC Armor Penetration'  => 'ARC armor penetration',
  'Damage'                 => 'damage value',
  'Fire Rate'              => 'fire rate',
  'Headshot Multiplier'    => 'headshot multiplier',
  'Range'                  => 'range',
  'Stability'              => 'stability',
  'Agility'                => 'agility',
  'Stealth'                => 'stealth rating',
  'Reload Time'            => 'reload time',
  'Effective Range'        => 'effective range',
);

# --- cell / text cleaning -------------------------------------------------
sub clean {
  my $c = shift // '';
  $c =~ s/\.mw-parser-output.*$//s;             # strip injected CSS to end of cell
  $c =~ s/!\[\]\([^)]*\)//g;                     # image markdown
  $c =~ s/\[([^\]]*)\]\([^)]*\)/$1/g;            # [label](url "title") -> label
  $c =~ s/\*\*//g;                               # bold markers
  $c =~ s/\s+/ /g;
  $c =~ s/^\s+|\s+$//g;
  return $c;
}
# split a markdown table row into trimmed-but-uncleaned cells (drop outer empties)
sub cells {
  my $line = shift;
  my @c = split /\|/, $line, -1;
  shift @c if @c && $c[0]  =~ /^\s*$/;           # leading empty before first |
  pop   @c if @c && $c[-1] =~ /^\s*$/;           # trailing empty after last |
  return map { my $x = $_; $x =~ s/^\s+|\s+$//g; $x } @c;
}

# --- parse one page into QA rows -----------------------------------------
sub extract {
  my ($file) = @_;
  open my $fh, '<:encoding(UTF-8)', $file or die "open $file: $!";
  my $raw = do { local $/; <$fh> };
  close $fh;
  my ($url)   = $raw =~ /^source:\s*(\S+)/m;
  my ($title) = $raw =~ /^title:\s*(.+?)\s*$/m;
  my ($asof)  = $raw =~ /^retrieved:\s*(\S+)/m;
  $asof ||= '2026-06-14';
  return () unless $title;
  $raw =~ s/\A---\n.*?\n---\n//s;                # drop frontmatter
  my @lines = split /\n/, $raw;
  my $tier  = tier_for($file);

  my @rows; my $n = 0;
  (my $slug = lc $title) =~ s/[^a-z0-9]+/-/g; $slug =~ s/^-|-$//g; $slug ||= 'page';
  my %seenq;
  my $add = sub {
    my ($q, $a, $type, $ev, $volatile) = @_;
    return unless defined $a && length $a;
    return if $seenq{lc $q}++;                   # de-dup within page
    $n++;
    push @rows, {
      id          => sprintf('%s-r%03d', $slug, $n),
      question    => $q,
      answer      => $a,
      qa_type     => $type,
      source_tier => $tier,
      source_url  => $url // '',
      evidence    => $ev,
      as_of       => ($volatile ? $asof : undef),
      confidence  => 1.0,
      gen         => 'rule',
    };
  };

  # locate first heading; everything before it (pipe rows) is the infobox
  my $first_h = $#lines + 1;
  for my $i (0 .. $#lines) { if ($lines[$i] =~ /^##\s/) { $first_h = $i; last } }
  my @ibox = grep { /^\s*\|/ } @lines[0 .. $first_h - 1];

  # --- intro sentence ---
  my $intro;
  for my $i (0 .. $first_h - 1) {
    next if $lines[$i] =~ /^\s*\|/;                       # not a table row
    if ($lines[$i] =~ /^\s*(?:The\s+)?\*\*\Q$title\E\*\*\s+(?:is|are)\b/) {
      $intro = clean($lines[$i]); last;
    }
  }
  if ($intro) {
    $add->("What is the $title in ARC Raiders?", $intro, 'factual', $intro, 0);
  }

  # --- rarity + category from infobox (category = cell right above rarity) ---
  my ($rarity, $rarity_raw, $category, $cat_raw);
  for my $i (0 .. $#ibox) {
    my @c = cells($ibox[$i]);
    next unless @c;
    my $v = clean($c[0]);
    if ($RARITY{$v} && !$rarity) {
      $rarity = $v; $rarity_raw = $ibox[$i];
      for (my $j = $i - 1; $j >= 0; $j--) {               # nearest non-empty cell above
        my @p = cells($ibox[$j]); next unless @p;
        my $pv = clean($p[0]);
        next if $pv eq '' || $pv eq $title;
        $category = $pv; $cat_raw = $ibox[$j]; last;
      }
      last;
    }
  }
  $add->("What is the rarity of the $title in ARC Raiders?",
         "The $title is $rarity rarity.", 'factual', clean($rarity_raw), 0) if $rarity;
  if ($category && $category !~ /^(Can Be Found In|Recycles Into)$/) {
    $add->("What type of item is the $title in ARC Raiders?",
           "The $title is a $category.", 'factual', clean($cat_raw), 0);
  }

  # --- labeled infobox stat rows (weapons, gear) ---
  for my $line (@ibox) {
    my @c = cells($line);
    next unless @c >= 2;
    my $label = clean($c[0]);
    next unless $STAT{$label};
    my @vals = grep { length } map { clean($_) } @c[1 .. $#c];
    next unless @vals;
    my $val = join ' / ', @vals;
    next if $val =~ /^\s*$/;
    $add->("What is the $STAT{$label} of the $title in ARC Raiders?",
           "The ${title}'s $STAT{$label} is $val.", 'mechanic', $line, 1);
  }

  # --- price / weight (CSS-marked numbers) ---
  if ($raw =~ /([\d,]+(?:\.\d+)?)\.mw-parser-output \.template-price/) {
    my $p = $1;
    $add->("What is the base sell value of the $title in ARC Raiders?",
           "The $title has a base value of $p.", 'mechanic', "$p", 1);
  }
  if ($raw =~ /([\d,]+(?:\.\d+)?)\.mw-parser-output \.template-weight/) {
    my $w = $1;
    $add->("What is the weight of the $title in ARC Raiders?",
           "The $title weighs $w.", 'mechanic', "$w", 1);
  }

  # --- section walker: collect heading -> (lines) ---
  my %sec; my $cur;
  for my $line (@lines) {
    if ($line =~ /^##\s+(.+?)\s*$/) { $cur = $1; $sec{$cur} //= []; next }
    push @{ $sec{$cur} }, $line if defined $cur;
  }

  # --- Sources: where to obtain / which ARC drop it ---
  if (my $s = $sec{'Sources'}) {
    my @b = grep { /\S/ && /^\s*[*+-]/ } @$s;
    my @methods = map { my $m = clean($_); $m =~ s/^[*+\-]\s*//; $m } @b;
    @methods = grep { length && $_ !~ /^(ARC)$/ } @methods;
    if (@methods) {
      my $list = join '; ', @methods;
      my $evid = join "\n", @b;
      $add->("Where can you obtain the $title in ARC Raiders?",
             "The $title can be obtained through: $list.", 'factual', $evid, 0);
    }
  }

  # --- crafting tables: how to craft + what it makes ---
  for my $head ('Required Materials to Craft', 'Crafting') {
    my $body = $sec{$head} or next;
    my @tl = grep { /^\s*\|/ } @$body;
    next unless @tl >= 3;                          # header + sep + >=1 row
    my @hdr = map { clean($_) } cells($tl[0]);
    my %col; $col{$hdr[$_]} = $_ for 0 .. $#hdr;
    my ($ii, $ri, $qi) = ($col{Ingredients}, $col{Requirements}, $col{Result});
    next unless defined $ii && defined $qi;
    for my $r (@tl[2 .. $#tl]) {
      my @c = cells($r);
      my $ing = clean($c[$ii] // '');
      my $req = defined $ri ? clean($c[$ri] // '') : '';
      my $res = clean($c[$qi] // '');
      next unless length $ing && length $res;
      (my $resname = $res) =~ s/^\d+×\s*//; $resname =~ s/\s+[IVX]+$//;  # strip qty + tier
      if ($head eq 'Required Materials to Craft' || $resname =~ /^\Q$title\E/) {
        my $a = "The $title is crafted from $ing"
              . ($req ? " (requires: $req)" : '') . ".";
        $add->("How do you craft the $title in ARC Raiders?", $a, 'mechanic', $r, 1);
        last;   # one canonical recipe is enough
      }
    }
  }

  # --- what can be crafted USING this item (it appears in Ingredients) ---
  for my $head ('Crafting') {
    my $body = $sec{$head} or next;
    my @tl = grep { /^\s*\|/ } @$body;
    next unless @tl >= 3;
    my @hdr = map { clean($_) } cells($tl[0]);
    my %col; $col{$hdr[$_]} = $_ for 0 .. $#hdr;
    my ($ii, $qi) = ($col{Ingredients}, $col{Result});
    next unless defined $ii && defined $qi;
    my (%made, $evid);
    for my $r (@tl[2 .. $#tl]) {
      my @c = cells($r);
      my $ing = clean($c[$ii] // '');
      next unless $ing =~ /\Q$title\E/;
      my $res = clean($c[$qi] // '');
      $res =~ s/^\d+×\s*//;
      $res =~ s/\s+[IVX]+$//;                       # collapse weapon tiers (Bettina I/II -> Bettina)
      next unless length $res;
      next if $res =~ /^\Q$title\E/;               # skip self/tier-ups
      $made{$res} = 1; $evid //= $r;
    }
    my @items = sort keys %made;
    if (@items) {
      @items = @items[0 .. 7] if @items > 8;       # cap list length
      $add->("What can you craft using $title in ARC Raiders?",
             "$title is used to craft: " . join(', ', @items) . ".",
             'mechanic', $evid, 1);
    }
  }

  return @rows;
}

# --- main -----------------------------------------------------------------
my @argv = @ARGV;
if (@argv && $argv[0] eq '-1') {
  binmode STDOUT;                  # encode_json already returns UTF-8 octets
  my $file = $argv[1] or die "usage: gen_qa_tables.pl -1 <file.md>\n";
  print encode_json($_), "\n" for extract($file);
  exit 0;
}

my $listfile = $argv[0] or die "usage: gen_qa_tables.pl <listfile> | -1 <file.md>\n";
open my $lf, '<:encoding(UTF-8)', $listfile or die "open $listfile: $!";
my @files = grep { /\S/ && -f $_ } map { chomp; $_ } <$lf>;
close $lf;

my ($ok, $skip, $empty, $qa) = (0, 0, 0, 0);
for my $file (@files) {
  my $out = outpath($file);
  if (-s $out) { $skip++; next; }                  # don't clobber existing (LLM) QA
  my @r = eval { extract($file) };
  if ($@) { warn "ERR $file: $@"; next; }
  # < 3 QA means the page lacks real item/weapon structure (only the intro matched) --
  # leave it for the MiniMax prose pass instead of blocking it with a thin stub.
  if (@r < 3) { $empty++; next; }
  make_path(dirname($out));
  open my $w, '>:raw', "$out.tmp" or do { warn "write $out\n"; next };  # encode_json = UTF-8 octets
  print $w encode_json($_), "\n" for @r;
  close $w;
  rename "$out.tmp", $out;
  $ok++; $qa += @r;
  printf "ok %-55s %d QA\n", $file =~ s{.*/}{}r, scalar @r;
}
printf "DONE: pages_written=%d skipped(existing)=%d no_structure=%d total_qa=%d\n",
  $ok, $skip, $empty, $qa;
