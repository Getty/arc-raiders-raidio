# _sources — crawl tools & URL lists

Not a content directory but the **workbench** the archive was built with.
Every run is reproducible and repeatable (the fetch scripts skip files that already
exist, so they only pick up what is missing).

The scripts here are tracked — they're generic and describe *how* fetching
works, not *which* sites. The concrete inputs (title/URL lists, raw caches) and
the exact re-run commands are gitignored; see `MANIFEST.local.md` at the repo
root for those.

## Scripts
- `fetch_mediawiki.py` — generic MediaWiki crawler (API `allpages` → `parse&prop=text`
  → `markdownify`). Works against any MediaWiki instance.
  Args: `<api_base> <titles_file> <out_dir> <wiki_label> <page_url_base>`.
- `fetch_fextralife.py` — crawler for a specific fan-wiki platform (sitemap →
  HTML → targeted content container → `markdownify`).
  Args: `<urls_file> <out_dir> <base_url> [label]`.
- `fetch_arcnews.py` — crawler for the official site's news/patch-notes index
  (index → article HTML → `markdownify`). Args: `<out_dir>`.
- `fetch_static.py` — generic static-HTML crawler (`<main>`/`<article>` → `markdownify`),
  takes a URL list or a sitemap. The default choice for any new static source.
  Args: `<out_dir> <label> <urls_file | -sitemap URL>`.
- `fetch_reddit.py` — Reddit archive via **Arctic Shift** (Reddit itself blocks
  bulk access). Two-phase: (1) paginate posts in time segments, filter by
  selftext length → JSONL cache; (2) fetch the comment tree per post, sort
  into update eras, write Markdown.
  Args: `<out_dir> <jsonl_cache> <timeline_json> [min_len]`.

All scripts: ThreadPool, HTTP-429 backoff, `_fetch.log` in the target directory.
Dependencies: `markdownify`, `beautifulsoup4` (via pip).

## Data files (gitignored — local only)
- `update_timeline.json` — update eras (date/version/codename/folder name),
  generated from the official site's news. Drives the Reddit grouping.
- `reddit_posts.jsonl` — cache of the filtered Reddit posts (phase 1). Delete it to
  re-collect with a different threshold.
- `*_titles.txt`, `*_urls.txt` — per-source title/URL lists (input for
  `fetch_mediawiki.py` / `fetch_fextralife.py` / `fetch_static.py`).

## Re-run / update
The exact commands (with real hostnames and API endpoints) live in
`MANIFEST.local.md` at the repo root — gitignored on purpose, so the exact
scrape targets aren't published. Each command follows the `Args:` pattern
documented above per script.

For a fresh full pull, empty the target folder first (otherwise existing files are
skipped). Note that this only picks up *new* pages — pages whose content changed keep
their old file until it is deleted.
