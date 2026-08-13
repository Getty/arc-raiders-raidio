#!/usr/bin/env perl
# Augment the tool-use question variety via MiniMax -- but at the TEMPLATE level, not
# per-instance. We paraphrase a few dozen seed templates (with {item}/{a}/{b}/{rarity}/
# {ammo} placeholders) in ONE batched call; the new phrasings then propagate to every
# item when the spec instantiates them. Cheap (1 call) and rate-limit safe.
#
# Writes dataset/tooluse/paraphrases.json: { intent => [ template, variant, variant, ... ] }
# The spec (spec.metaforge.pl) loads this and uses seed+variants for each intent.
use strict;
use warnings;
use v5.36;
use utf8;
use lib 'dataset/bin';
use lib '/storage/raid/home/getty/dev/perl/langertha/lib';
use ARCQA qw( build_engine );
use JSON::MaybeXS qw( encode_json decode_json );
use File::Path qw( make_path );

# seed templates per intent -- placeholders MUST be preserved verbatim by the model
my %SEED = (
  stat_damage   => ['How much damage does the {item} do?', "What is the {item}'s damage?"],
  stat_fireRate => ['What is the fire rate of the {item}?'],
  stat_magazineSize => ['What is the magazine size of the {item}?'],
  stat_range    => ['What is the range of the {item}?'],
  stat_value    => ['How much is the {item} worth?'],
  stat_weight   => ['What is the weight of the {item}?'],
  get_item      => ['What is the {item} in ARC Raiders?', 'Tell me about the {item}.'],
  recipe        => ['How do you craft the {item}?', 'What is the recipe for the {item}?'],
  sources       => ['Where can I find the {item}?', 'How do you get the {item} in ARC Raiders?'],
  list_rarity   => ['Which {rarity} items are there?'],
  list_ammo     => ['Which weapons use {ammo}?'],
  compare       => ['Which does more damage, the {a} or the {b}?', 'Is the {a} or the {b} stronger?'],
);

my $N = $ENV{AUG_N} // 3;   # paraphrases per seed template

# build one compact request: numbered seeds -> JSON of paraphrases
my (@list, %idx, $i);
for my $intent (sort keys %SEED) {
  for my $t (@{ $SEED{$intent} }) {
    $i++; $idx{$i} = [$intent, $t];
    push @list, "$i. $t";
  }
}
my $listing = join "\n", @list;

my $SYS = <<'SYS';
You rewrite game-assistant question templates into natural alternative phrasings.
Rules:
- Keep every placeholder token EXACTLY as written: {item} {a} {b} {rarity} {ammo}. Never rename, translate or remove them.
- Keep the same meaning and the same placeholders; only vary the wording/register (casual, terse, full-sentence).
- English only. No numbering, no extra commentary.
Return ONLY a JSON object: { "<id>": ["variant 1", "variant 2", ...], ... } with one array per input id.
SYS

my $user = "Give $N alternative phrasings for each template id below.\n\n$listing";

my $mm = build_engine();
my $resp = eval {
  local $SIG{ALRM} = sub { die "timeout\n" };
  alarm($ENV{AUG_TIMEOUT} // 120);
  my $r = $mm->simple_chat({role=>'system',content=>$SYS},{role=>'user',content=>$user});
  alarm 0; $r;
};
alarm 0;
die "MiniMax call failed: $@" if $@;
my $txt = ref $resp && $resp->can('content') ? $resp->content : "$resp";
my $data = $mm->decode_loose_json($txt) or die "unparseable paraphrase JSON\n";

# assemble intent -> [seed templates + accepted variants]; only keep variants that
# preserve the placeholders of their seed (groundedness for templates)
my %out;
for my $intent (sort keys %SEED) { $out{$intent} = [ @{ $SEED{$intent} } ]; }
my ($kept, $dropped) = (0, 0);
for my $id (keys %$data) {
  my $meta = $idx{$id} or next;
  my ($intent, $seed) = @$meta;
  my @ph = $seed =~ /(\{\w+\})/g;                      # required placeholders
  my $vs = $data->{$id}; next unless ref $vs eq 'ARRAY';
  for my $v (@$vs) {
    next unless defined $v && length $v;
    my $ok = 1; for my $p (@ph) { $ok = 0 unless index($v, $p) >= 0 }
    if ($ok) { push @{ $out{$intent} }, $v; $kept++ } else { $dropped++ }
  }
}
# dedup per intent
for my $intent (keys %out) { my %u; $out{$intent} = [ grep { !$u{$_}++ } @{ $out{$intent} } ]; }

make_path('dataset/tooluse');
open my $w, '>:raw', 'dataset/tooluse/paraphrases.json' or die $!;
print $w JSON::MaybeXS->new(canonical=>1, utf8=>1, pretty=>1)->encode(\%out);
close $w;
printf "DONE: %d intents, variants kept=%d dropped(placeholder-loss)=%d -> dataset/tooluse/paraphrases.json\n",
  scalar(keys %out), $kept, $dropped;
printf "  %-16s %d phrasings\n", $_, scalar @{ $out{$_} } for sort keys %out;
