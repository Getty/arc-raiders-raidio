# ARC Raiders — Data Manifest

The **map** across all sources. Three layers, one rule:
**new data → new folder in the source layer → one line in the local manifest.**
That keeps it navigable.

```
arc-raiders/            (this repo = the data project)
├── scraps/             LAYER 1 – sources (raw parsed text), gitignored entirely
│   └── <domain>/          one folder + README per domain — see README.md "What's in git"
├── MANIFEST.md          LAYER 2 – this map (generic — no exact source list)
├── MANIFEST.local.md    LAYER 2, local – exact source list/counts/re-run commands (gitignored)
├── _sources/            pipeline – crawl scripts (tracked) + concrete inputs (local)
└── dataset/             LAYER 3 – generated datasets (the product)  ← see dataset/README.md
    ├── arc-raiders-qa.jsonl   grounded QA pairs
    └── tooluse/               function-calling traces  ← see dataset/tooluse/README.md
```

## Trust tiers
These decide what a source is good for in the dataset:

- **Tier A — canonical:** official/editorial facts (official site, publisher
  encyclopaedia entries, storefront page). Produces "golden" answers.
- **Tier B — community-factual:** wikis. Entity and stat facts, but redundant
  (several overlapping community wikis) → dedupe and date as snapshots.
- **Tier C — experience/opinion:** a large community-forum corpus. **Not**
  a fact source — its role is realistic *questions*, player vocabulary, and
  (optionally) community strategy with a disclaimer.

## Holdings (aggregate, as of 2026-06-19)
- **8 sources** across the three tiers above.
- **~20,000 files, ~270 MB** of parsed Markdown, local only (not in git).
- Exact per-source names, file counts, sizes and re-run commands:
  `MANIFEST.local.md` (gitignored — regenerate/maintain locally, see
  `.claude/agents/scraper.md`).

Live data (not archived, not in git either) comes from a game-data API via
`dataset/bin/fetch_metaforge.pl` — hundreds of items, quests, ARCs and traders.
It supplies volatile stats/values; the wiki crawl supplies drops and recipes.
`build_item_db.pl` merges both into `dataset/tooluse/items.hybrid.json`.

## Known data-quality points (to fix before dataset generation)
- **CSS junk in wiki pages:** infobox `<style>` blocks (`.mw-parser-output{…}`) and
  bare image links ended up in the Markdown. Needs a cleanup pass
  (see `dataset/README.md`).
- **Forum-post scores unreliable** (archive capture timing) — unusable for
  quality filtering.
- **Wiki redundancy/contradiction** across the several community wikis — check
  against Tier A on conflict.
- **Patch drift:** stats and meta change with every update; volatile facts need an
  `as_of` tag.
- **Domain-prefix artefact in the generated data:** 81 % of the QA questions end in
  "in ARC Raiders" (a fixed template suffix), 27 % of the tool-use traces contain it.
  Players never phrase it that way in voice — see `dataset/README.md`.

## Planned / possible further sources
_(when adding: create folder + README locally, add a row to `MANIFEST.local.md`)_
- Video transcripts (YouTube/Twitch) — Tier B/C depending on source
- Further web/wiki/news, press reviews — Tier A/B
- Structured/datamined data (JSON/CSV, item DBs) — Tier B
- Discord / own documents — Tier C
