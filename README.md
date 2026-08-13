# Raidio

Training-data work for an AI assistant for [ARC Raiders](https://arcraiders.com)
players — the aim is answering questions over Discord voice while people play,
grounded in real game data rather than memorised (and inevitably patch-stale)
numbers.

This repo is currently the first half of that: a scraped text corpus about the
game and a generated dataset (grounded QA pairs + tool-use traces) built from
it. The voice assistant itself is still in the design stage — nothing here
talks yet.

## Text archive (Layer 1)

As complete a collection as possible of **text sources about ARC Raiders**, as
parsed **Markdown**, organised as `scraps/domain/path/file.md`. Every source
domain has its own directory with a `README.md` explaining what is in it and
how it was collected.

This archive is Layer 1 of the pipeline — see `CLAUDE.md` for what it feeds
into, and `MANIFEST.md` for the map across all sources and their trust tiers.

**Note on what's in git:** the scraped source content itself is **not** committed —
it's large and reproducible, not the deliverable. What's tracked is the pipeline
(crawl scripts, structure, conventions) and the generated `dataset/`. See
"What's in git" below.

**As of:** 2026-06-19 · **Size:** ~20,000 Markdown files, ~270 MB (local only, not in git).

## Structure
```
arc-raiders/
├── README.md                         ← this overview
├── MANIFEST.md                       ← source map: trust tiers, structure, gaps
├── _sources/                         ← crawl scripts (tracked) + concrete inputs (local only)
├── scraps/                           ← gitignored — see MANIFEST.md
│   └── <domain>/                        one folder per source
│       └── README.md                    what it is, how it was fetched, completeness
└── dataset/                          ← the product: generated QA + tool-use datasets, own README
```

Each `scraps/<domain>/` folder is named after the site it came from and holds one
Markdown file per page, plus its own `README.md`. `scraps/` as a whole is
gitignored (see "What's in git"); locally it currently holds 8 source folders,
spanning the three trust tiers below.

## Trust tiers
- **Tier A — canonical:** official/editorial sources (official site, publisher
  encyclopaedia entries, storefront page). Produces "golden" answers.
- **Tier B — community-factual:** wikis. Entity and stat facts, but redundant across
  several wikis → dedupe and date as snapshots.
- **Tier C — experience/opinion:** a large community-forum text corpus (Reddit).
  **Not** a fact source — its role is realistic *questions*, player vocabulary, and
  (optionally) community strategy with a disclaimer.

## What's in git
- **Tracked:** this README, `MANIFEST.md`, `_sources/*.py` + `_sources/README.md`
  (the generic crawl scripts and pipeline docs), and all of `dataset/` (the
  generated product).
- **Not tracked (`.gitignore`):** all of `scraps/` (the raw scraped archive,
  one folder per domain), and the concrete crawl inputs in `_sources/`
  (title/URL lists, raw JSONL caches, the update timeline). These are large,
  fully reproducible from the scripts, and we deliberately don't publish an
  exact list of which sites/pages we scrape.
- The exact current source list, counts and re-run commands live in
  `MANIFEST.local.md` — gitignored, regenerate/maintain it locally.

## Conventions
- **One file = one page.** The filename is the page title or URL slug;
  path-unsafe characters replaced (`/` → `__`, `:` → `∶`, `+` → space).
- **YAML frontmatter** in every content file: `title`, `source` (original URL),
  `wiki`/`site`, `retrieved` (crawl date).
- **Internal links** are rewritten to absolute URLs of the respective source.
- `_fetch.log` in every crawled directory documents the run
  (total/ok/skip/error + error list).
- **Source content keeps its original language.** Some sources are in their
  original non-English language by nature (e.g. a German community wiki); it is
  not translated. Everything the project itself writes (READMEs, code,
  comments) is English.

## Method (short)
MediaWiki sources via the API (`action=parse&prop=text`) → `markdownify`.
Some sources go via HTML fetch + targeted container extraction (BeautifulSoup)
→ `markdownify`; others via the generic static crawler (`<main>`/`<article>`
extraction). Reddit via the **Arctic Shift** archive (Reddit itself blocks bulk
access), filtered by text content and grouped by update era.
Crawl4AI (`mcp__crawl4ai__md`) was used to scout individual pages first.
All scripts live in `_sources/` — see `_sources/README.md` for the mechanics,
and `MANIFEST.local.md` (local, gitignored) for the exact re-run commands.

## Deliberate limits / optional additions
Not everything findable is in scope — some editorial guide sites and full-text
press reviews are skipped as largely redundant with what's already archived
(overview and quotes for those are already covered via the encyclopaedia
entry and its references). Images/assets, storefront user reviews, and
video/social content are referenced only, not archived. See
`MANIFEST.local.md` for the concrete list and reasoning.

> Time-sensitive content (storefront review scores, "Map Conditions" on a
> front page) are snapshots from the crawl date.
