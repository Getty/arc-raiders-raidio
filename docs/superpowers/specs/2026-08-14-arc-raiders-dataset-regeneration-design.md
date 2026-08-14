# ARC Raiders — Dataset Regeneration Design

**Status:** Draft for review
**Date:** 2026-08-14
**Scope:** Regenerate the existing QA and tool-use datasets (1010 + 15.716 traces) under the new rules in `.claude/agents/voice-nlu.md`, add Tier A generation, and add an explicit Semantic Frame catalogue as the spine of the language layer.

## Goals

1. **Make the Semantic Frame catalogue explicit.** Today the 7 MCP tools in `spec.metaforge.pl` implicitly define the frames; this design pulls that out into a first-class artifact (`dataset/frames/`) that both the QA and the tool-use pipelines consume. Single source of truth for the language layer.
2. **Drop the "ARC Raiders" domain prefix** from ≥ 95 % of user turns (currently 81 % of QA, 27 % of tool-use). Domain framing belongs in the system prompt and in refusal answers — not in every user utterance.
3. **Grow the negative / out-of-domain share** from 9 / 15.716 (~0.06 %) to ≥ 2.000 / 15.000 (~13 %). Three source mix: curated, rule-based, LLM-generated (with adversarial filter).
4. **Add Tier A generation** from the ~81 canonical pages (arcraiders.com news, Wikipedia, Steam). Currently all 1.010 QA pairs are Tier B.
5. **Rebalance tool-use traces** away from `get_item_stat` (5.715 / 15.716 = 36 %) toward a more even distribution that exercises all frames.
6. **Make German a first-class layer** in the frame schema; ship bilingual triggers and ASR-corrupted variants for the tool-use set. QA answers remain English.
7. **Wire up quests, traders, ARCs** that are already fetched into `metaforge_*.json` but currently have no tools in the spec.

## Non-goals

- Full-scale regeneration of all ~20k source pages (deferred to a later iteration).
- Tier C as an answer source (only as a question donor in a later iteration).
- Live hardware tests (TTS, ASR end-to-end).
- Model training itself — this design delivers data; training is a separate pipeline.
- Adding a new MCP server. The existing MetaForge-style surface is what we plan against.

## Background

The project is a corpus + dataset pipeline for an ARC Raiders voice assistant.
Three layers (from `CLAUDE.md`):

1. `scraps/<domain>/` — raw parsed text sources (gitignored).
2. `MANIFEST.md` / `MANIFEST.local.md` — map over sources.
3. `dataset/` — the product: grounded QA pairs and tool-use traces.

Current state (from `dataset/README.md`, `dataset/tooluse/README.md`):

| Artifact | Volume | Status |
|---|---:|---|
| `arc-raiders-qa.jsonl` | 1.010 | Tier B only, 116 source pages, 81 % have "in ARC Raiders" prefix |
| `arc-tooluse.jsonl` | 15.716 | 7 tools, English-only, 9 negatives, 27 % have "ARC Raiders" prefix |
| `verified/` | — | does not exist; `verify_qa.pl` is written but never run |
| Frame catalogue | — | implicit in spec; no explicit catalog |

The new rules live in `.claude/agents/voice-nlu.md`, section "Working rules". They define: no domain prefix in user turns; grounded-or-refused; speakable answers; ASR-robust triggers; German matters; distribution is part of the design; explicit frame catalogue.

## Architecture decisions

### Frame catalogue as the spine

**Decision:** The Semantic Frame catalogue (`dataset/frames/*.json`) is the spine. The QA generators and the tool-use spec both consume it. The hand-written `spec.metaforge.pl` is replaced by a thin builder that derives `tools[]` and `generators[]` from the frames.

**Why:** Two reasons. First, the rules say frames are the abstraction — "Every trace in `dataset/tooluse/` is implicitly a frame realisation — make it explicit." Second, a single source of truth means future languages, tools, or answer shapes are config changes, not code changes.

**Trade-off:** Larger upfront investment than a direct patch. If the frame schema turns out wrong, the generators and the spec both have to iterate. We accept this because the alternative (frame catalogue as documentation, not consumed by generators) leaves two divergent sources of truth.

### Frame schema

```jsonc
{
  "name": "get_item_stat",
  "type": "mechanic",                       // intent category
  "description": "Player asks for one stat of an item (damage, range, value, ...).",

  "triggers": [
    { "lang": "en", "surface": "how much damage does the {item} do" },
    { "lang": "en", "surface": "what is the {item}'s damage" },
    { "lang": "de", "surface": "wie viel schaden macht die {item}" },
    { "lang": "de", "surface": "was ist der schaden der {item}" },
    { "lang": "asr-en", "surface": "how much damidge does the {item} due" },
    { "lang": "asr-de", "surface": "vie viel schaden macht die {item}" }
  ],

  "core": [
    { "name": "ITEM",  "type": "entity",  "resolver": "items.hybrid.json" },
    { "name": "STAT",  "type": "enum",    "resolver": "frame.stat_keys" }
  ],
  "non_core": [],

  "binding": {
    "tool": "get_item_stat",
    "args_template": { "id": "<ITEM.resolved_id>", "stat": "<STAT>" }
  },

  "degradation": {
    "missing_ITEM": "Which item?",
    "missing_STAT": "Damage, range, value, weight — which one?"
  },

  "answer_shape": "one_sentence",           // one_sentence | speakable_list | refusal
  "speakable_examples": [
    "The Ferro does 40 damage."
  ],

  "prefix_policy": "strip",                 // strip | keep_5pct | always
  "qa_type": "mechanic",                    // maps to dataset schema's qa_type
  "tier_eligible": ["A", "B"],              // which source tiers ground this frame

  "question_templates_by_stat": {
    "damage":       ["How much damage does the {item} do?", "What is the {item}'s damage?"],
    "fireRate":     ["What is the fire rate of the {item}?"],
    "magazineSize": ["What is the magazine size of the {item}?"],
    "range":        ["What is the range of the {item}?"],
    "stability":    ["What is the stability of the {item}?"],
    "agility":      ["What is the agility of the {item}?"],
    "stealth":      ["What is the stealth rating of the {item}?"],
    "value":        ["How much is the {item} worth?", "What does the {item} sell for?"],
    "weight":       ["What is the weight of the {item}?", "How heavy is the {item}?"]
  }
}
```

#### Field semantics

- `triggers[]`: per-entry `lang` value. `en` and `de` for normal triggers; `asr-en` and `asr-de` for ASR-corrupted variants. ASR variants are sourced from a hand-built phonetic-rule list (`dataset/frames/_asr/phonetic_rules.json`) plus a hand list of the ~50 most-mentioned items/enemies/quests/maps — not LLM-generated (too expensive, too unreliable).
- `core` / `non_core`: explicit role list. Missing `core` slot triggers the `degradation.<missing>` question. Missing `non_core` slot falls back to default or is omitted.
- `binding`: tool name + args template with `<NAME.resolved_id>` placeholders. The `ITEM.resolved_id` symbol is replaced at runtime by the slot resolver's id slug (e.g. `ferro`).
- `answer_shape`: one of `one_sentence`, `speakable_list`, `refusal`. Drives the speakable-answer check in tests.
- `prefix_policy`: `strip` removes the domain prefix from ~95 % of generated questions; `keep_5pct` keeps it on 5 % as a robustness hedge; `always` never strips. Per-frame, not global, because refusal answers need the domain name.
- `tier_eligible`: which source tiers may ground this frame. Tier A is canonical; Tier B is community-factual; Tier C is for question phrasing only, never for answers.

### Frames shipped in this iteration

Ten functional frames plus three small negative-side frames:

| Frame | Binding tool | Tier-eligible | Notes |
|---|---|---|---|
| `get_item_stat` | `get_item_stat` | A, B | numeric stat queries |
| `get_item` | `get_item` | A, B | full item description |
| `craft_recipe` | `get_recipe` | A, B | ingredients + requirements |
| `locate_item` | `item_sources` | A, B | "where do I find X" |
| `enemy_drops` | `item_sources` (filtered) | A, B | "what does enemy X drop" |
| `compare_gear` | `compare_items` | A, B | "which does more damage" |
| `list_by_rarity` | `list_items` | A, B | "which rare items" |
| `list_by_ammo` | `list_items` | A, B | "which weapons use medium ammo" |
| `list_quests` | `list_quests` (NEW) | A, B | quest listing by map/trader |
| `trader_inventory` | `trader_inventory` (NEW) | A, B | "what does Celeste sell" |
| `list_arcs` | `list_arcs` (NEW) | A, B | ARC enemy listing |
| `counter_enemy` | `list_arcs` + `item_sources` | A, B | "how do I deal with ARC X" |
| `refuse_out_of_scope` | — (no tool) | — | refuses weather, sports, general knowledge |
| `small_talk` | — (no tool) | — | "hi", "thanks", "what can you do" |

The list lives in `dataset/frames/_index.json` and is the entry point for every consumer.

## Pipeline reorganization

### Before

```
scraps/<domain>/*.md
   ├─→ gen_qa.pl          (LLM via ARCQA)             → raw/...qa.jsonl
   ├─→ gen_qa_tables.pl   (rule-based, table pages)   → raw/...qa.jsonl
   ├─→ gen_qa_enemies.pl  (rule-based, enemy pages)   → raw/...qa.jsonl
   ├─→ merge_qa.pl                                     → arc-raiders-qa.jsonl
   └─→ verify_qa.pl                                    → verified/...qa.jsonl  (never run)

metaforge_*.json + wiki crawl
   ├─→ build_item_db.pl                               → items.hybrid.json
   ├─→ augment_questions.pl                           → paraphrases.json
   └─→ gen_tool_training.pl --spec spec.metaforge.pl  → arc-tooluse.jsonl
```

### After

```
scraps/<domain>/*.md
   │
   ├─→ clean_sources.pl         (NEW, idempotent)      → scraps/<domain>/*.md  (in-place)
   │
   ├─→ gen_qa_frames.pl         (NEW, replaces gen_qa.pl as LLM entry)
   │      reads frames/_index.json, filters by tier_eligible, calls ARCQA::generate
   │      → raw/...qa.jsonl
   │
   ├─→ gen_qa_tables.pl         (REFACTORED — templates now from frames/<x>.json)
   ├─→ gen_qa_enemies.pl        (REFACTORED — dto.)
   │
   ├─→ gen_qa_tier_a.pl         (NEW)                  → raw/...qa.jsonl
   │      listfile: _sources/tier_a_pages.txt (gitignored)
   │
   ├─→ gen_negatives.pl         (NEW, three-source mix)
   │      reads frames/_negatives/{curated.json,rule_based.pl,llm.json}
   │      → negatives.jsonl (intermediate)
   │
   ├─→ merge_qa.pl              (unchanged)            → arc-raiders-qa.jsonl
   └─→ verify_qa.pl             (unchanged)            → verified/...qa.jsonl

dataset/frames/_index.json + tool_defaults.json + generators/<frame>.pl
   ├─→ augment_questions.pl      (REFACTORED — per-frame per-lang)
   │      → paraphrases.json (new shape: {frame: {lang: {stat: [...]}}})
   └─→ gen_tooluse_frames.pl     (NEW, replaces gen_tool_training.pl as entry)
          reads frames, builds spec, wires negatives, applies caps
          → arc-tooluse.jsonl
          → verified/_tooluse_report.txt (after verify_tooluse.pl)
```

### What changes where

- `gen_qa_tables.pl` and `gen_qa_enemies.pl`: rule extraction stays; question templates and answer templates move to the frame. The two generators now load `dataset/frames/<name>.json` and call `qfor_frame(name, vars)` to instantiate questions.
- `gen_qa.pl` is removed. `gen_qa_frames.pl` becomes the single LLM entry; it iterates over `dataset/raw/.../_listfile.txt` (one per page list) and calls `ARCQA::generate`.
- `augment_questions.pl`: changes from one batched MiniMax call over all templates to ~20 per-frame-per-lang calls (10 frames × 2 langs). Output schema gains a `frame` and `lang` dimension.
- `spec.metaforge.pl`: becomes a thin Perl module (~30 lines) that loads `tool_defaults.json`, walks `dataset/frames/`, and assembles `{system, tools, generators}` from the union of frame bindings.
- `gen_tool_training.pl`: stays unchanged. It is the stable engine layer.

## QA generator refactor

The rule-based generators currently hard-code question templates in `%STAT` (gen_qa_tables) and `%FIELD` (gen_qa_enemies), with `" in ARC Raiders"` appended on most templates. After the refactor:

1. The `%STAT` / `%FIELD` hashes are removed.
2. Each generator loads its frame via a helper `load_frame($name)` that reads `dataset/frames/<name>.json`, merges in `paraphrases.json[<frame>][<lang>]` for each available language, and returns the resolved object.
3. The generator iterates over `$frame->{question_templates_by_stat}{$label}` (or equivalent) instead of `sprintf($FIELD{$label}, $title)`.
4. A new helper `apply_prefix_policy($question, $frame)` removes `" in ARC Raiders"` (and the German equivalent) per `$frame->{prefix_policy}`. For `keep_5pct` it leaves the prefix in ~5 % of cases.
5. The answer templates remain in the generator (they depend on the wiki infobox structure), but the **question** comes from the frame and the **value** from the infobox — the question-formatter becomes thin glue.

### Drops frame split

`"What does the Snitch drop?"` is split out into a dedicated `enemy_drops` frame with binding to `item_sources` filtered by `enemy_id`. The current generator emits two questions ("What does X drop in ARC Raiders?" and "What loot can you get from X?") with the same evidence; after the refactor both roll up to one frame with two triggers.

### What does not change

- The rule extraction itself (infobox rows, Loot section link frequency, Codex block).
- The `gen: "rule"` provenance tag.
- `confidence: 1.0` for rule-based output.

## Tool-use spec as derived artifact

`spec.metaforge.pl` becomes a thin Perl module:

```perl
# GENERATED FILE — re-built from dataset/frames/_index.json + tool_defaults.json.
use strict; use warnings; use v5.36;
use JSON::MaybeXS qw(decode_json);

my @frames = glob('dataset/frames/*.json');
my %tools;
my @gens;
for my $f (sort @frames) {
  next if $f =~ m{_negatives/|/_index\.json$|_asr/|_tests/};
  my $fr = decode_json(slurp($f));
  push @gens, build_generator_for($fr);    # loads generators/<name>.pl
  if (my $b = $fr->{binding}) {
    $tools{$b->{tool}} //= $tool_defaults{$b->{tool}};
  }
}
return { system => $SYS, tools => [ values %tools ], generators => \@gens };
```

The hand-written files under this layer are:

- `dataset/tooluse/tool_defaults.json` — tool name → MCP description + parameters schema. One source of truth for the MCP `tools/list` interface.
- `dataset/tooluse/generators/<frame>.pl` — one small Perl sub per frame that produces cases from `items.hybrid.json`. Each generator uses `qfor_frame(name, vars)` for question instantiation.

New tools (`list_quests`, `trader_inventory`, `list_arcs`) are added by creating a frame + a `tool_defaults.json` entry. No spec edits.

### Per-intent caps and rebalance

`dataset/tooluse/_caps.json` carries the per-intent trace caps:

| Intent | Current | Target |
|---|---:|---:|
| `get_item_stat` | 5.715 | ~2.500 |
| `get_item` | 4.696 | ~3.000 |
| `locate_item` / `item_sources` | 3.752 | ~3.000 |
| `craft_recipe` / `get_recipe` | 1.272 | ~1.200 |
| `compare_gear` / `compare_items` | 120 | ~500 |
| `list_*` (rarity, ammo, quests, traders, arcs) | 48 | ~600 |
| `negatives` | 9 | ~2.000 |
| `chain:search+stat` | 104 | ~200 |
| New frames (drops, counter_enemy) | 0 | ~1.500 |
| **Total** | **15.716** | **~15.000** |

`gen_tooluse_frames.pl` caps each generator at its target before returning the spec. The cap is enforced per-intent, not per-generator, because several frames may share an intent label.

## Negative pipeline

Three sources, merged into one file:

```
dataset/frames/_negatives/
├── curated.json          # ~50 hand-written
├── rule_based.pl         # "in-domain word in out-of-domain context" generator
└── llm.json              # LLM-generated, adversarial-filtered, ~1.000
```

### Curated

A small hand-curated set covers the canonical refusal types: out-of-scope general knowledge ("what's the weather"), in-domain words in real-world contexts ("anvil recipe for blacksmithing"), subjective questions ("is this a good game"), small talk ("hi", "thanks"), and capability questions ("what can you help with"). Each entry has a `frame` reference (`refuse_out_of_scope` or `small_talk`).

### Rule-based

Deterministic, no LLM. Reads `items.hybrid.json`, `metaforge_arcs.json`, `metaforge_quests.json`, `metaforge_traders.json` and emits templates per entity:

```
"What's the {item}'s resale value at a pawn shop?"
"Can I take the {arc} home as a pet?"
"What does the {item} taste like?"
"Recipe for {item}-flavored cake?"
"Ist der {arc} stubenrein?"
"Schmeckt die {item} nach Hähnchen?"
```

A second class within `rule_based.pl` covers Discord squad chatter — utterances a player might say in voice that are *not* addressed to the assistant:

```
"Move, there's a {arc} behind you!"
"I just looted a {item}, nice!"
"Anyone seen the {item} yet?"
"Yo, did you grab the {item}?"
"Pass me the {item}."
```

These are tagged `frame: small_talk` (or `frame: no_frame_voiced` for the truly ambiguous ones) and tell the model when *not* to fire a tool.

### LLM-generated with adversarial filter

Per frame, one MiniMax call: *"Generate 50 spoken, mid-raid, Discord-voice utterances where the speaker is NOT asking the assistant anything relevant, using items/enemies/quests from this game."* Output lands in `_negatives/_llm_candidates.json`. A second pass with the adversarial filter:

```
SYS: You are an adversarial filter for a Discord-voice assistant training dataset.
For each candidate utterance, decide:
  keep: true ONLY if a tool call would be incorrect or unnecessary.
  reason: one short sentence.
Return JSON {"verdicts": [{"surface": "...", "keep": bool, "reason": "..."}]}.
```

Survivors land in `llm.json`. Iterate until ~1.000 survivors accumulate or the filter stabilizes at zero acceptance.

### Output shape (all three sources)

```json
{
  "frame": "small_talk" | "refuse_out_of_scope" | "no_frame_voiced",
  "lang": "en" | "de",
  "is_asr_corrupted": false,
  "surface": "...",
  "tool": null,
  "answer": "..."
}
```

`gen_tooluse_frames.pl` merges all three sources, dedupes by `surface` hash, caps at 2.000.

## Tier A generation

### Why now

Tier A sources are the canonical facts (official site, Wikipedia, Steam). They provide "golden" answers. Today `tier_for` returns `'A'` for arcraiders.com, en.wikipedia.org, and store.steampowered.com, but no page list exists for these tiers and no QA is generated from them.

### Inputs

- `_sources/tier_a_pages.txt` (gitignored, per CLAUDE.md): list of ~81 paths under `scraps/`. Hand-built from `MANIFEST.local.md` row 1 (78 arcraiders.com news, 2 Wikipedia, 1 Steam).
- `arcraiders.com/news/<slug>.md` — patch notes / news. Each gets ~5–8 QA of `qa_type: temporal` ("What did patch 1.3.0 change about ...").
- `en.wikipedia.org/wiki/ARC_Raiders.md` and `.../Embark_Studios.md` — encyclopaedic; both `qa_type: lore` and `qa_type: factual` are expected.
- `store.steampowered.com/app/1808500/ARC_Raiders.md` — game description, specs, editions. Mostly `qa_type: factual`.

### Runner

A new `bin/gen_qa_tier_a.pl` wraps `ARCQA::generate` with `tier: A`. The system prompt gets a stricter variant:

```
This is a Tier A (canonical/editorial) source. Every answer must be
verbatim or near-verbatim from the document — paraphrase sparingly.
Volatile facts get as_of; stable facts (lore, history) do not. If a fact
is not in the document, skip it.
```

Tier A is exclusively LLM-generated — there is no structural regularity in news articles or encyclopaedic entries to exploit with rule extraction.

### Expected volume

| Source | Pages | QA/page | Total |
|---|---:|---:|---:|
| `arcraiders.com/news` | 77 | 5–8 | ~400–600 |
| `arcraiders.com/index` | 1 | 10+ | ~10+ |
| `en.wikipedia.org` | 2 | 10+ | ~20+ |
| `store.steampowered.com` | 1 | 10+ | ~10+ |
| **Tier A total** | **~81** | — | **~450–650 QA** |

Tier A raises the share of `qa_type: temporal` from 0.2 % (2 / 1.010) to ~25–35 % of the Tier A subset, which itself is ~30 % of the new merged QA set.

## Source cleanup pass

`ARCQA::clean_source` already strips `.mw-parser-output` lines and bare image markdown, but `arcraiders.com/news` and a few wiki pages still contain inline CSS, empty link constructs, and stray HTML entities. A new `bin/clean_sources.pl` runs over `scraps/` in place, idempotently, with a `.md.bak` file on first run only.

Cleanup rules:
- Drop lines containing `style="..."` outside tables.
- Drop empty link constructs (`[]()`, `[#](#)`).
- Drop inline `__NOTOC__` and similar MediaWiki magic.
- Replace HTML entities (`&nbsp;`, `&amp;`, `&quot;`) with their Unicode equivalents.
- Trim runs of blank lines to two.

The script is idempotent: running it twice produces the same output as running it once.

## German integration

### Scope

- **Frame schema is language-independent.** Frame definitions carry `triggers[]` with `lang` values; the same frame can have English, German, and ASR triggers without forking.
- **Triggers and tool-use traces are bilingual.** `augment_questions.pl` runs per-frame-per-language (10 frames × 2 langs ≈ 20 MiniMax calls). German paraphrases are validated separately.
- **QA answers remain English.** German is wired only into the trigger / ASR / slot-matching layer. This matches the current MetaForge data (English item names). Bilingual QA answers are deferred to a future iteration when MetaForge or a parallel source supplies German names.
- **Spec system prompt stays English.** This is correct for LoRA training where the language is implicit from the adapter.

### ASR variants

Not LLM-generated. Two sources:

1. `dataset/frames/_asr/phonetic_rules.json` — small rule list mapping likely Whisper/Google-STT substitutions for the most-mentioned game vocabulary (Ferro, Bettina, Anvil, Matriarch, Vulcano, Torrente, Speranza, Topside, Buried City, Spaceport, Dam, etc.). Patterns: substitution of one vowel, dropped consonants, German vowels rendered with English sounds, and the like.
2. A hand list of the ~50 most-mentioned items + enemies + quests + maps with their most likely ASR substitutions, attached to the frame triggers as `lang: asr-en` or `lang: asr-de` entries.

ASR variants appear only in the tool-use training set, not in QA. QA questions come from the wiki noun (clean).

### Paraphrase output

`paraphrases.json` becomes:

```json
{
  "get_item_stat": {
    "en": { "damage": [...], "fireRate": [...] },
    "de": { "damage": [...], "fireRate": [...] }
  },
  ...
}
```

A `TRAIN_LANG` env flag (`en` | `de` | `both`, default `both`) on `gen_tooluse_frames.pl` controls which languages are mixed into the trace output. With `both`, English is weighted ~70 % and German ~30 % (matches the corpus).

## Verify + tests

### Verify stages

- `verify_qa.pl` (existing, unchanged): LLM-based groundedness check on `dataset/raw/**/*.qa.jsonl`. Output to `dataset/verified/`. This iteration is the first time it runs end-to-end.
- `verify_tooluse.pl` (new, parallel to `verify_qa.pl`): per trace, checks (a) assistant `tool_calls` conform to system `tools[]` schema, (b) tool result types match `tool_calls.args`, (c) assistant final answer is grounded in tool result, (d) negatives have no `tool_calls`. Output: `dataset/verified/_tooluse_report.txt`.

### Frame tests (`dataset/frames/_tests/`)

- `schema.t` — JSON-schema-validates every frame file.
- `coverage.t` — every tool in `tool_defaults.json` has ≥ 1 frame binding it.
- `grounding.t` — for every frame, one fixture (question + tool args + expected result + answer) exists and passes a mini groundedness check.
- `degradation.t` — for every frame with non-empty `core`, the degradation question is non-empty and ≤ 12 words (speakable).
- `negatives.t` — every entry in `curated.json` and `rule_based.pl` output has `tool: null` and `frame ∈ {refuse_out_of_scope, small_talk, no_frame_voiced}`.

Tests run with `prove dataset/frames/_tests/`.

### Generator snapshot tests (`dataset/_tests/`)

For each generator (`gen_qa_tables.pl`, `gen_qa_enemies.pl`, `gen_qa_frames.pl`, `gen_tooluse_frames.pl`, `gen_negatives.pl`):
- Fixture directory `dataset/_tests/fixtures/<gen>/` with 3–5 hand-picked source pages.
- Snapshot file `dataset/_tests/<gen>.snapshot.json` with the expected output schema and key invariants (per-intent counts, prefix-strip rate, frame coverage).
- Test runs the generator against fixtures, compares output to snapshot.

Snapshots are committed. Update is explicit when intentional.

### Distribution tests (`dataset/_tests/distribution.t`)

Runs on the final merged dataset (`arc-raiders-qa.jsonl`, `arc-tooluse.jsonl`):
- `get_item_stat` ≤ 2.500 traces.
- Negatives ≥ 2.000 traces.
- Each frame in `_index.json` has ≥ 1 trace (tool-use) or ≥ 1 QA pair (QA).
- "ARC Raiders" / "in ARC Raiders" prefix in ≤ 5 % of user turns.
- German traces: 20–40 % of total.
- Tier A QA: ≥ 400 pairs.

A failing distribution test is a generator re-run signal.

## Migration plan

### Step 0 — Preparation (parallel-safe)

- Write `bin/clean_sources.pl`. Run once over `scraps/` (creates `.md.bak` backups).
- Create `dataset/frames/` directory tree.
- Create `dataset/tooluse/tool_defaults.json` with the 7 existing + 3 new tools.

### Step 1 — Frame skeleton

- Write `dataset/frames/_index.json`.
- Write the 13 frame files.
- Write `_asr/phonetic_rules.json` + ASR hand list.
- Write `dataset/frames/_tests/{schema,coverage,degradation,negatives}.t`.

### Step 2 — QA generators refactor

- Refactor `gen_qa_tables.pl` and `gen_qa_enemies.pl` to load from frames.
- Write generator snapshot tests.
- Re-run on the 116 Tier B pages → new `dataset/raw/`.

### Step 3 — Tier A

- Build `_sources/tier_a_pages.txt` (gitignored, per CLAUDE.md).
- Write `bin/gen_qa_tier_a.pl`.
- Extend `ARCQA.pm` with `tier_a_strict` mode.
- Re-run on ~81 Tier A pages.

### Step 4 — Negative pipeline

- Hand-curate `curated.json` (~50 entries).
- Write `_negatives/rule_based.pl` (in-domain word out-of-domain + squad chatter).
- Generate `llm.json` via MiniMax + adversarial filter.

### Step 5 — German

- Refactor `augment_questions.pl` to per-frame-per-lang calls.
- Run it; produce new `paraphrases.json`.

### Step 6 — Tool-use spec + generators

- Write `tool_defaults.json` (full, 10 tools).
- Write `generators/<frame>.pl` × 10.
- Rewrite `spec.metaforge.pl` as the thin builder.
- Write `_caps.json`.
- Write `gen_tooluse_frames.pl`.

### Step 7 — Tool-use generation + verify

- Run `gen_tooluse_frames.pl --spec spec.metaforge.pl --out arc-tooluse.jsonl`.
- Run `verify_tooluse.pl`.
- Run distribution tests.

### Step 8 — Verify + merge (QA)

- Run `verify_qa.pl` over all `dataset/raw/**/*.qa.jsonl`.
- Run `merge_qa.pl` to produce final `arc-raiders-qa.jsonl`.
- Run distribution tests.

### Step 9 — Docs + commit

- Update `MANIFEST.local.md` (gitignored) with new counts and Tier A list.
- Update `MANIFEST.md` (tracked) with aggregate counts.
- Update `dataset/README.md` and `dataset/tooluse/README.md` status sections.
- Commit per step (small, traceable).

## Open questions

- **Tier C questions.** We do not use Reddit questions in this iteration; that requires a separate design (which subreddit threads, how to score, how to merge into paraphrases). Deferred.
- **Multi-step chain traces for new frames.** `counter_enemy` (`list_arcs` → `item_sources`) and `trader_inventory` → `get_item_stat` are candidate multi-step chains. Add to `_caps.json` if/when needed.
- **German item names.** Bilingual QA answers are blocked on a source of German item names. Out of scope for this iteration.
- **Frame schema versioning.** Not addressed. If frames evolve later, we add a `schema_version` field and a migration step. Not needed for the first cut.

## Self-review

### Placeholders

- "TBD", "TODO": none.
- Open questions are explicitly listed in the Open Questions section, not left as inline placeholders.

### Internal consistency

- The frame schema in §"Frame schema" is the same shape referenced by every consumer (§"Pipeline reorganization", §"QA generator refactor", §"Tool-use spec").
- The rebalance numbers in §"Per-intent caps and rebalance" match the generator snapshot tests in §"Generator snapshot tests".
- The Tier A expected volume in §"Tier A generation" matches the distribution test in §"Distribution tests".

### Scope check

- One design, one implementation plan. The migration plan in §"Migration plan" has 10 steps but each is a single coherent unit of work.
- The plan does not include model training, live ASR/TTS, or corpus expansion — those are separate pipelines.

### Ambiguity check

- "Strip the domain prefix" is unambiguous: remove the trailing `" in ARC Raiders"` substring from the question string; for German triggers, remove `" in ARC Raiders"` if present or `" in ARC"` variants if the paraphraser introduced them. The 5 % retention rate is per-frame and per-language, computed deterministically over the trace id.
- "ASR-corrupted" means `lang ∈ {asr-en, asr-de}` on a trigger. The triggers are not generated by LLM; they come from `phonetic_rules.json` and the ASR hand list.
- "Tier A" means `tier_for` returns `'A'`, which is the set `en.wikipedia.org | arcraiders.com | store.steampowered.com`. No re-classification.
- "Bilingual" means per-language MiniMax paraphrase batches, validated independently, merged into a per-frame-per-stat `paraphrases.json`.

## Review

Reviewer: please check (a) the frame schema captures what you intend, (b) the negative pipeline's three sources are the right mix, (c) the per-intent caps match the distribution you want to teach, (d) the migration order is workable, and (e) the open questions are accurate.

Once approved, the next step is the writing-plans skill to produce the per-step implementation plan.
