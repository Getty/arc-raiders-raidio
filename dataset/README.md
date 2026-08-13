# dataset/ — training data for the ARC Raiders assistant

The **product**: training data generated **from** the sources (Layer 1), grounded
(every answer carries a verbatim evidence quote), never free-handed.

Two datasets, two jobs:

- `arc-raiders-qa.jsonl` — **grounded QA pairs**. Teaches domain knowledge and the
  habit of answering from evidence.
- `tooluse/arc-tooluse.jsonl` — **function-calling traces**. Teaches the assistant to
  *look values up* instead of memorising them. See `tooluse/README.md`.

## Goal
A factual game assistant: where/what/how questions about items, drops, quests, maps,
enemies and mechanics. Core = Tier A + B; Reddit (Tier C) supplies realistic questions
and the vocabulary players actually use.

## Schema (one JSON line per QA pair)
```json
{
  "id": "arc-assessor-002",
  "question": "What mechanical consequence occurs when the ARC Assessor is breached?",
  "answer": "When breached, the ARC Assessor calls down a deadly squadron of ARC machines near its location, making it a dangerous encounter for players.",
  "qa_type": "mechanic",         // factual | mechanic | lore | temporal | strategy
  "source_tier": "B",            // A | B | C
  "source_url": "https://arcraiders.wiki/wiki/ARC_Assessor",
  "evidence": "Whenever breached, a deadly squadron of ARC is called down near its location.",
  "as_of": "2026-06-14",         // snapshot date/patch for volatile facts; null = stable (lore)
  "confidence": 1.0
}
```
`qa_type`: **factual** (stats/drops) · **mechanic** (how X works) · **lore**
(world/setting, stable) · **temporal** (what patch X changed) · **strategy**
(community tactics, Tier C, with disclaimer).

## Folder layout
```
dataset/
├── README.md
├── bin/                  ← the generators (Perl) — see below
├── prototype/            ← hand-written examples (format/quality reference) — START HERE
├── raw/                  ← raw generated QA per source page (.qa.jsonl)
├── verified/             ← after dedupe + groundedness check (not created yet)
├── arc-raiders-qa.jsonl  ← merged QA dataset
└── tooluse/              ← function-calling traces + the item DB behind them
```

## Generators (`bin/`)
Two strategies, deliberately:

- **Rule-based, no LLM** — `gen_qa_tables.pl`, `gen_qa_enemies.pl`. For infobox and
  table-heavy wiki pages, where the structure is regular enough to extract facts
  directly. Cheaper, faster, and **cannot hallucinate** (`confidence: 1.0`,
  `"gen": "rule"`). Reasoning models also time out on these pages.
- **LLM-based** — `ARCQA.pm` + `gen_qa.pl` / `gen_qa_seq.pl` / `gen_qa_batch.pl`, via
  `Langertha::Engine::MiniMax`. For prose pages, where meaning has to be understood
  rather than parsed.

`merge_qa.pl` merges `raw/**/*.qa.jsonl` into the final file. `verify_qa.pl` is the
adversarial check.

Prefer the rule-based path wherever the source structure allows it.

## Pipeline
1. **Cleanup** of the sources: strip CSS/image junk from wiki Markdown (see `MANIFEST.md`).
2. **Chunking:** split each source file into meaningful sections (wiki: per section;
   Reddit: post + top answers).
3. **Generation:** rule-based where possible, LLM otherwise — grounded QA pairs in the
   schema above. Reddit posts → used as *questions* only; answers come from Tier A/B.
4. **Dedupe:** cluster similar questions by embedding (4 wikis = a lot of redundancy).
5. **Verify (adversarial):** a second pass checks that `answer` actually follows from
   `evidence` → reject what does not.
6. **Balance:** mix in refusal and "depends on meta" pairs, even out the `qa_type`
   distribution.

Scaling this to ~20k source files is a multi-agent workflow (fan-out generation →
verify stage).

## Current state (2026-06-24)

| | |
|---|---|
| `arc-raiders-qa.jsonl` | 1010 pairs, from 116 source pages |
| `qa_type` | mechanic 581 · factual 393 · lore 25 · strategy 9 · temporal 2 |
| `source_tier` | **B only (1010)** — Tier A is not generated yet |
| `tooluse/arc-tooluse.jsonl` | 15,716 traces (see `tooluse/README.md`) |

- [x] Schema defined
- [x] Prototype (`prototype/`) — patterns across Tier A/B, qa_types factual/mechanic/lore/temporal
- [x] Rule-based generators for table/infobox pages
- [x] Tool-use traces at scale
- [ ] Cleanup pass over the sources
- [ ] Tier A + C generation
- [ ] Dedupe + verify pass (`verified/` does not exist yet)
- [ ] Generation at full scale (116 of ~20k pages done)

## Known problems to fix before training

- **Domain-prefix artefact.** 820 of 1010 questions (81 %) end in "in ARC Raiders" —
  a fixed suffix in the rule-based templates; 27 % of the tool-use traces carry it too.
  This is redundant (a LoRA adapter is always active, the domain is implicit) and, worse,
  it does not match how the assistant will actually be used: nobody says "in ARC Raiders"
  out loud mid-raid. The domain framing belongs in the **system prompt**, once, and in
  the refusal answers — not in 820 user turns. Keep a small share (~5 %) with the prefix
  for robustness. Fix at the source: `bin/gen_qa_tables.pl`, `bin/gen_qa_enemies.pl`,
  `bin/augment_questions.pl`, `tooluse/spec.metaforge.pl`, `tooluse/paraphrases.json`.
- **No negatives, no out-of-domain.** Once every example is in-domain, the model loses
  the ability to notice when it is *not* being addressed — critical on Discord voice,
  where squad chatter runs alongside. `arc-tooluse.jsonl` has 9 negative traces out of
  15,716; the QA set has none.
- **Tier imbalance.** Everything is Tier B. The canonical sources (Tier A) that should
  provide the golden answers have not been generated from yet.
- **Question phrasing is written, not spoken.** See `.claude/agents/voice-nlu.md`.
