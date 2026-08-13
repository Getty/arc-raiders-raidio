# MCP tool-surface SPEC for the MetaForge-style ARC Raiders data API.
# Consumed by dataset/bin/gen_tool_training.pl. This file IS the swappable part:
# a different MCP server -> a different spec file -> different training data.
#
# Returns { system, tools (== MCP tools/list), generators (data -> cases) }.
use strict;
use warnings;
use v5.36;
use utf8;
use JSON::MaybeXS qw( decode_json );

# stat key -> human label (used in answers)
my %STAT = (
  damage=>'damage', fireRate=>'fire rate', magazineSize=>'magazine size', range=>'range',
  stability=>'stability', agility=>'agility', stealth=>'stealth', value=>'base value', weight=>'weight',
);

# Seed question templates per intent ({item}/{a}/{b}/{rarity}/{ammo} placeholders).
# augment_questions.pl paraphrases these via MiniMax into paraphrases.json; we merge
# the variants on top of the seeds at load time, so question variety scales without
# touching the engine. Falls back to seeds alone if paraphrases.json is absent.
my %SEED = (
  stat_damage=>['How much damage does the {item} do?', "What is the {item}'s damage?"],
  stat_fireRate=>['What is the fire rate of the {item}?'],
  stat_magazineSize=>['What is the magazine size of the {item}?'],
  stat_range=>['What is the range of the {item}?'],
  stat_stability=>['What is the stability of the {item}?'],
  stat_agility=>['What is the agility of the {item}?'],
  stat_stealth=>['What is the stealth rating of the {item}?'],
  stat_value=>['How much is the {item} worth?', 'What does the {item} sell for?'],
  stat_weight=>['What is the weight of the {item}?', 'How heavy is the {item}?'],
  get_item=>['What is the {item} in ARC Raiders?', 'Tell me about the {item}.'],
  recipe=>['How do you craft the {item}?', 'What is the recipe for the {item}?'],
  sources=>['Where can I find the {item}?', 'How do you get the {item} in ARC Raiders?'],
  list_rarity=>['Which {rarity} items are there?'],
  list_ammo=>['Which weapons use {ammo}?'],
  compare=>['Which does more damage, the {a} or the {b}?', 'Is the {a} or the {b} stronger?'],
);
my %TMPL = %SEED;
if (-s 'dataset/tooluse/paraphrases.json') {                 # merge MiniMax variants
  open my $pf, '<:raw', 'dataset/tooluse/paraphrases.json' or die $!;
  my $p = eval { decode_json(do { local $/; <$pf> }) }; close $pf;
  if (ref $p eq 'HASH') {
    for my $intent (keys %$p) {
      my %u; $TMPL{$intent} = [ grep { !$u{$_}++ } @{ $SEED{$intent} // [] }, @{ $p->{$intent} } ];
    }
  }
}
# instantiate all templates for an intent, substituting placeholders -> arrayref of questions
sub qfor {
  my ($intent, %v) = @_;
  my $ts = $TMPL{$intent} // []; my @out;
  for my $t (@$ts) {
    (my $q = $t) =~ s/\{(\w+)\}/exists $v{$1} ? $v{$1} : "{$1}"/ge;
    push @out, $q;
  }
  return \@out;
}
sub sname { (my $n = shift) =~ s/\s+[IVX]+$//; $n }          # drop weapon tier for nicer prose
sub statval { my ($it,$k)=@_; $k eq 'value' ? $it->{value} : $k eq 'weight' ? $it->{weight} : $it->{stats}{$k} }
sub is_num  { defined $_[0] && $_[0] =~ /^-?\d+(?:\.\d+)?$/ }
# a weapon has an ammo type or a weapon-ish item_type -- gates weapon stat questions
# so we never ask "how much damage does [consumable] do"
sub is_weapon {
  my $it = shift;
  return 1 if $it->{ammo_type};
  return 1 if ($it->{item_type} // '') =~ /rifle|pistol|smg|shotgun|lmg|sniper|marksman|launcher|machine gun|carbine|revolver|bow/i;
  return 0;
}
# stats that only make sense for weapons (vs value/weight which apply to everything)
my %WEAPON_STAT = map { $_ => 1 } qw( damage fireRate magazineSize range stability agility stealth );

my $RARITIES = [qw(Common Uncommon Rare Epic Legendary)];

return {
  system =>
    'You are a factual assistant for the game ARC Raiders. Answer questions about items, '
  . 'weapons, stats, crafting and where to find things by calling the provided tools to look '
  . 'up current game data. Never guess or rely on memory for numbers, recipes or drop sources '
  . '-- always call a tool, then answer concisely from the tool result.',

  tools => [
    { type => 'function', function => {
      name => 'search_items',
      description => 'Search items by name; optional item_type/rarity filter. Returns matching items (id, name, type, rarity).',
      parameters => { type=>'object', properties => {
        query => {type=>'string', description=>'Name or partial name.'},
        item_type => {type=>'string'}, rarity => {type=>'string', enum=>$RARITIES},
      }, required => ['query'] } } },
    { type => 'function', function => {
      name => 'get_item',
      description => 'Full record for one item by id slug: description, item_type, rarity, value, weight, stats.',
      parameters => { type=>'object', properties => { id => {type=>'string', description=>'Item id slug, e.g. "ferro".'} }, required => ['id'] } } },
    { type => 'function', function => {
      name => 'get_item_stat',
      description => 'One specific stat value for an item (damage, fireRate, magazineSize, range, stability, value, weight, ...).',
      parameters => { type=>'object', properties => {
        id => {type=>'string'}, stat => {type=>'string', description=>'Stat key, e.g. "damage".'},
      }, required => ['id','stat'] } } },
    { type => 'function', function => {
      name => 'list_items',
      description => 'List items filtered by rarity, item_type and/or ammo_type. Returns item names.',
      parameters => { type=>'object', properties => {
        rarity => {type=>'string', enum=>$RARITIES}, item_type => {type=>'string'}, ammo_type => {type=>'string'},
      } } } },
    { type => 'function', function => {
      name => 'compare_items',
      description => 'Compare two items on a stat and report which is higher.',
      parameters => { type=>'object', properties => {
        id_a => {type=>'string'}, id_b => {type=>'string'}, stat => {type=>'string'},
      }, required => ['id_a','id_b','stat'] } } },
    { type => 'function', function => {
      name => 'get_recipe',
      description => 'Crafting recipe for an item: ingredients and workbench/requirements.',
      parameters => { type=>'object', properties => { id => {type=>'string'} }, required => ['id'] } } },
    { type => 'function', function => {
      name => 'item_sources',
      description => 'Where an item is obtained: scavenging areas, ARC enemy drops, traders, crafting.',
      parameters => { type=>'object', properties => { id => {type=>'string'} }, required => ['id'] } } },
  ],

  generators => [
    # --- get_item_stat: one number per item/stat ---
    sub {
      my $db = shift; my @cases;
      for my $it (@{ $db->{items} }) {
        my $name = sname($it->{name});
        for my $k (qw(damage fireRate magazineSize range stability value weight)) {
          next if $WEAPON_STAT{$k} && !is_weapon($it);     # no "damage of a banana"
          my $v = statval($it, $k);
          next unless defined $v && $v ne '';
          next if is_num($v) && $v == 0 && $k ne 'value' && $k ne 'weight';
          my $label = $STAT{$k};
          push @cases, {
            tool => 'get_item_stat',
            args => { id => $it->{id}, stat => $k },
            result => { id => $it->{id}, stat => $k, value => $v },
            questions => qfor("stat_$k", item => $name),
            answer => "The ${name}'s $label is $v.",
          };
        }
      }
      return @cases;
    },

    # --- get_item: "what is X" ---
    sub {
      my $db = shift; my @cases;
      for my $it (@{ $db->{items} }) {
        next unless $it->{rarity} || $it->{item_type};
        my $name = sname($it->{name});
        my $desc = ($it->{rarity} ? lc($it->{rarity}).' ' : '') . ($it->{item_type} // 'item');
        push @cases, {
          tool => 'get_item',
          args => { id => $it->{id} },
          result => { id=>$it->{id}, name=>$it->{name}, item_type=>$it->{item_type},
                      rarity=>$it->{rarity}, value=>$it->{value} },
          questions => qfor('get_item', item => $name),
          answer => "The $it->{name} is a $desc"
                  . (defined $it->{value} ? " with a base value of $it->{value}." : "."),
        };
      }
      return @cases;
    },

    # --- get_recipe ---
    sub {
      my $db = shift; my @cases;
      for my $it (@{ $db->{items} }) {
        my $r = $it->{recipe} or next;
        next unless $r->{ingredients};
        my $name = sname($it->{name});
        push @cases, {
          tool => 'get_recipe',
          args => { id => $it->{id} },
          result => { id=>$it->{id}, ingredients=>$r->{ingredients}, requirements=>$r->{requirements} },
          questions => qfor('recipe', item => $name),
          answer => "The $name is crafted from $r->{ingredients}"
                  . ($r->{requirements} ? " (requires: $r->{requirements})." : "."),
        };
      }
      return @cases;
    },

    # --- item_sources / what drops it ---
    sub {
      my $db = shift; my @cases;
      for my $it (@{ $db->{items} }) {
        my @s = @{ $it->{sources} // [] }; next unless @s;
        my $name = sname($it->{name});
        push @cases, {
          tool => 'item_sources',
          args => { id => $it->{id} },
          result => { id => $it->{id}, sources => \@s },
          questions => qfor('sources', item => $name),
          answer => "The $name can be obtained through: " . join('; ', @s) . ".",
        };
      }
      return @cases;
    },

    # --- list_items: by rarity / by ammo_type ---
    sub {
      my $db = shift; my @cases;
      my (%rar, %ammo);
      for my $it (@{ $db->{items} }) {
        push @{ $rar{$it->{rarity}} }, sname($it->{name}) if $it->{rarity};
        push @{ $ammo{$it->{ammo_type}} }, sname($it->{name}) if $it->{ammo_type};
      }
      for my $r (sort keys %rar) {
        my %u; my @n = grep { !$u{$_}++ } @{ $rar{$r} };  # dedup names
        next if @n < 2;
        @n = @n[0..24] if @n > 25;                       # cap list length
        push @cases, {
          tool => 'list_items', args => { rarity => $r },
          result => { rarity => $r, items => \@n, count => scalar @n },
          questions => qfor('list_rarity', rarity => $r),
          answer => "Some $r items: " . join(', ', @n) . ".",
        };
      }
      for my $a (sort keys %ammo) {
        my @n = @{ $ammo{$a} }; next if @n < 2;
        push @cases, {
          tool => 'list_items', args => { ammo_type => $a },
          result => { ammo_type => $a, items => \@n, count => scalar @n },
          questions => qfor('list_ammo', ammo => $a),
          answer => "Weapons that use $a: " . join(', ', @n) . ".",
        };
      }
      return @cases;
    },

    # --- compare_items: pairs of real weapons on damage, within the same item_type ---
    sub {
      my $db = shift; my @cases;
      my @w = grep { is_weapon($_) && is_num(statval($_,'damage')) && statval($_,'damage') > 0 } @{ $db->{items} };
      my %byt; push @{ $byt{ $_->{item_type} // '?' } }, $_ for @w;   # group by weapon class
      for my $type (sort keys %byt) {
        # one representative per weapon family (drop tier dups: Bettina I/II/III -> Bettina)
        my %fam; for my $it (@{ $byt{$type} }) { $fam{ sname($it->{name}) } //= $it }
        my @g = map { $fam{$_} } sort keys %fam;
        next if @g < 2;
        for (my $i = 0; $i + 1 < @g; $i++) {                           # consecutive pairs within the class
          my ($a, $b) = ($g[$i], $g[$i+1]);
          my ($na,$nb) = (sname($a->{name}), sname($b->{name}));
          my ($da,$db2) = (statval($a,'damage'), statval($b,'damage'));
          my $ans = $da == $db2 ? "The $na and $nb have equal damage ($da)."
                  : $da > $db2  ? "The $na has more damage ($da vs $db2)."
                  :               "The $nb has more damage ($db2 vs $da).";
          push @cases, {
            tool => 'compare_items',
            args => { id_a => $a->{id}, id_b => $b->{id}, stat => 'damage' },
            result => { stat=>'damage', $a->{id}=>$da, $b->{id}=>$db2, higher=>($da>=$db2?$a->{id}:$b->{id}) },
            questions => qfor('compare', a => $na, b => $nb),
            answer => $ans,
          };
        }
      }
      return @cases;
    },

    # --- MULTI-STEP chains: resolve the id via search_items, THEN query it ---
    # Teaches the model to look up an unknown id slug before calling id-based tools.
    sub {
      my $db = shift; my @cases;
      my @weapons = grep { is_weapon($_) && is_num(statval($_,'damage')) && statval($_,'damage') > 0 } @{ $db->{items} };
      my $i = 0;
      for my $it (@weapons) {
        last if @cases >= 80;                       # cap: keep the dataset balanced
        next if $i++ % 2;                           # sample every other weapon
        my $name = sname($it->{name});
        my $hit  = { id => $it->{id}, name => $it->{name}, item_type => $it->{item_type}, rarity => $it->{rarity} };
        my $dmg  = statval($it, 'damage');
        push @cases, {
          _label => 'chain:search+stat',
          steps => [
            { tool => 'search_items', args => { query => $name },
              result => { query => $name, items => [ $hit ] } },
            { tool => 'get_item_stat', args => { id => $it->{id}, stat => 'damage' },
              result => { id => $it->{id}, stat => 'damage', value => $dmg } },
          ],
          questions => qfor('stat_damage', item => $name),
          answer => "The $name does $dmg damage.",
        };
      }
      return @cases;
    },

    # --- NEGATIVE: answer WITHOUT a tool (chit-chat, capability, out-of-scope) ---
    # Teaches the model NOT to fire a tool when none is needed.
    sub {
      my @neg = (
        [ "Hello!", "Hi! I'm your ARC Raiders assistant. Ask me about item stats, values, crafting recipes, where things drop, traders or quests." ],
        [ "Hey, can you help me?", "Of course. I can look up ARC Raiders game data \x{2014} weapon stats, item values, recipes, drop sources, traders and quests. What do you need?" ],
        [ "Thanks, that's perfect!", "You're welcome! Anything else about ARC Raiders I can look up?" ],
        [ "What can you help me with?", "I answer factual ARC Raiders questions by looking up game data: item and weapon stats, base values, crafting recipes, where items are found, traders and quests." ],
        [ "What's the weather like today?", "I can only help with ARC Raiders game data, not real-world information like the weather." ],
        [ "Who won the 2022 World Cup?", "That's outside my scope \x{2014} I only answer questions about the game ARC Raiders." ],
        [ "Write me a poem about my cat.", "I'm focused on ARC Raiders game data, so I can't help with that. But I can look up weapons, items or recipes for you." ],
        [ "Is ARC Raiders a good game?", "That's subjective and not something I can look up. I provide factual game data \x{2014} stats, values, recipes and drop locations. Want me to check something?" ],
        [ "Tell me a joke.", "Not my department \x{2014} I stick to ARC Raiders game data. Ask me about an item, weapon or recipe instead." ],
      );
      return map { { _label => 'no_tool', questions => [ $_->[0] ], answer => $_->[1] } } @neg;
    },
  ],
};
