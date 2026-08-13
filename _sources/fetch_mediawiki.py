#!/usr/bin/env python3
"""Fetch all articles of a MediaWiki wiki, render to Markdown, store one file per page.

Usage: fetch_mediawiki.py <api_base> <titles_file> <out_dir> <wiki_label> <page_url_base>
  api_base      e.g. https://<wiki-host>/w/api.php
  titles_file   newline-separated list of page titles
  out_dir       directory to write <title>.md files into
  wiki_label    human label for frontmatter
  page_url_base e.g. https://<wiki-host>/wiki/   (title appended, spaces->_)
"""
import sys, os, re, json, time, urllib.request, urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from markdownify import markdownify as md

RETRIEVED = "2026-06-14"
UA = {'User-Agent': 'Mozilla/5.0 (ARC Raiders text archival; research)'}

def fetch(url):
    req = urllib.request.Request(url, headers=UA)
    delay = 2
    for attempt in range(5):
        try:
            return urllib.request.urlopen(req, timeout=60).read()
        except urllib.error.HTTPError as e:
            if e.code == 429 and attempt < 4:
                time.sleep(delay)
                delay *= 2
                continue
            raise

def safe_name(title):
    # keep readable; replace path-hostile chars
    return title.replace('/', '__').replace(':', '∶') + '.md'

def strip_tags(s):
    return re.sub(r'<[^>]+>', '', s).strip()

def clean_md(text, page_url_base):
    # drop MediaWiki [edit]/[edit source] section links
    text = re.sub(r'\[edit\]\([^)]*\)(\[edit source\]\([^)]*\))?', '', text)
    # absolutize relative wiki links: ](/wiki/X -> ](https://host/wiki/X
    host = re.match(r'(https?://[^/]+)', page_url_base).group(1)
    text = re.sub(r'\]\((/[^)]+)', lambda m: '](' + host + m.group(1), text)
    text = re.sub(r'\n{3,}', '\n\n', text)
    return text.strip()

def process(api_base, title, out_dir, wiki_label, page_url_base):
    out_path = os.path.join(out_dir, safe_name(title))
    if os.path.exists(out_path) and os.path.getsize(out_path) > 0:
        return ('skip', title)
    q = api_base + '?' + urllib.parse.urlencode({
        'action': 'parse', 'page': title, 'prop': 'text|displaytitle',
        'format': 'json', 'formatversion': '2', 'redirects': '1'})
    try:
        d = json.loads(fetch(q))
        if 'error' in d:
            return ('error', f"{title}: {d['error'].get('code')}")
        html = d['parse']['text']
        disp = strip_tags(d['parse'].get('displaytitle', title)) or title
        body = clean_md(md(html, heading_style="ATX", strip=['script', 'style']), page_url_base)
        page_url = page_url_base + urllib.parse.quote(title.replace(' ', '_'))
        fm = (f"---\ntitle: {disp}\nsource: {page_url}\nwiki: {wiki_label}\n"
              f"retrieved: {RETRIEVED}\n---\n\n# {disp}\n\n{body}\n")
        with open(out_path, 'w', encoding='utf-8') as f:
            f.write(fm)
        return ('ok', title)
    except Exception as e:
        return ('error', f"{title}: {type(e).__name__} {e}")

def main():
    api_base, titles_file, out_dir, wiki_label, page_url_base = sys.argv[1:6]
    os.makedirs(out_dir, exist_ok=True)
    titles = [t for t in open(titles_file, encoding='utf-8').read().splitlines() if t.strip()]
    log_path = os.path.join(out_dir, '_fetch.log')
    counts = {'ok': 0, 'skip': 0, 'error': 0}
    errors = []
    with ThreadPoolExecutor(max_workers=5) as ex:
        futs = {ex.submit(process, api_base, t, out_dir, wiki_label, page_url_base): t for t in titles}
        for i, fut in enumerate(as_completed(futs), 1):
            status, info = fut.result()
            counts[status] += 1
            if status == 'error':
                errors.append(info)
            if i % 50 == 0:
                print(f"[{wiki_label}] {i}/{len(titles)} ok={counts['ok']} skip={counts['skip']} err={counts['error']}", flush=True)
    with open(log_path, 'w', encoding='utf-8') as f:
        f.write(f"Fetched {wiki_label} on {RETRIEVED}\n")
        f.write(f"total={len(titles)} ok={counts['ok']} skip={counts['skip']} error={counts['error']}\n\n")
        if errors:
            f.write("ERRORS:\n" + "\n".join(errors) + "\n")
    print(f"DONE [{wiki_label}] total={len(titles)} ok={counts['ok']} skip={counts['skip']} error={counts['error']}", flush=True)

if __name__ == '__main__':
    main()
