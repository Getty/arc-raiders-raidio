# ARC Raiders — Player Assistant

Training-data pipeline and model work for an **AI assistant that helps ARC Raiders
players**, including **talking to them over Discord voice while they play**.

Two halves:

1. **Corpus + datasets** (where the repo is today) — scrape every text source about
   the game, then generate grounded training data from it: QA pairs and tool-use /
   function-calling traces.
2. **The assistant itself** (design stage) — speech in, speech out, low latency,
   answers grounded in tools rather than memorised numbers.

## Why tools, not memorised facts

Balance patches move damage values, prices and recipes every few weeks. A model that
memorised them hallucinates stale numbers. So the target behaviour is: understand the
player's utterance → call a tool → answer from the tool result. `dataset/tooluse/`
trains exactly that.

## Layout

```
scraps/<domain>/  Layer 1 — sources: raw parsed text, one folder per domain, each with a README
MANIFEST.md       Layer 2 — the map over all sources (trust tiers, structure, gaps)
_sources/         crawl scripts + URL lists (Python)
dataset/          Layer 3 — the product: QA dataset + tool-use traces (Perl)
```

**One rule: new data → new folder in the source layer → one line in `MANIFEST.local.md`.**
A source folder without a README is an incomplete source folder.

## What's in git

`scraps/` (one folder per domain) and the concrete crawl inputs in `_sources/`
(title/URL lists, raw caches, timelines) are **gitignored** — they're large, fully
reproducible from the scripts, and we deliberately don't publish an exact list of
which sites/pages we scrape. Tracked instead: the crawl scripts and pipeline docs
(`_sources/*.py`, READMEs), `MANIFEST.md` (generic — tiers and structure, no exact
source list), and all of `dataset/` (the actual product). The exact current
source list, counts and re-run commands live in `MANIFEST.local.md` at the repo
root — gitignored, maintained locally. See `README.md` and `.gitignore` for the
mechanics.

Keep this split when writing docs: name platform *categories* freely (a wiki, a
forum archive, the official site), but don't hardcode which exact domains/pages
are scraped into anything git-tracked (READMEs, `CLAUDE.md`, agent files) — that
detail belongs in `MANIFEST.local.md`.

## Conventions

- **Everything the project itself writes is in English** — READMEs, code comments,
  commit messages, agent files. Scraped source content keeps its original language
  (some sources are non-English by nature); it is not translated.
- One file = one page. YAML frontmatter (`title`, `source`, `wiki`/`site`, `retrieved`)
  on every content file. Path-unsafe characters replaced (`/` → `__`, `:` → `∶`).
- Volatile facts carry an `as_of` date. Lore does not.
- Fetch scripts are **resumable**: they skip files that already exist, so a re-run only
  fills gaps. To force a full refresh, empty the target folder first.

## Stack

- **Crawling:** Python 3 + `markdownify`, `beautifulsoup4`. Scripts in `_sources/`.
- **Dataset generation:** Perl (`dataset/bin/`), `Langertha::Engine::MiniMax` for
  LLM calls, `WWW::MetaForge` for live game data. Rule-based generators where the
  source structure allows it — they are cheaper and cannot hallucinate.
- **Research tooling:** prefer `mcp__crawl4ai__md` over `WebFetch`, `mcp__serper__google_search`
  over `WebSearch`.

## Agents

- `scraper` — owns source acquisition: crawlers, new sources, re-runs, coverage, cleanup.
- `voice-nlu` — owns the language layer: **Semantic Frames**, intent/slot design, dialogue
  state, ASR/TTS constraints, and the training data shaped by all of it.

Route work to them rather than doing it ad hoc; they carry the context the task needs.
