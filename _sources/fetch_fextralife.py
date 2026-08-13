#!/usr/bin/env python3
"""Fetch all pages of a Fextralife-style wiki (from a sitemap url list),
extract main content (#wiki-content-block), store as Markdown.

Usage: fetch_fextralife.py <urls_file> <out_dir> <base_url> [label]
  base_url  e.g. https://<wiki>.wiki.fextralife.com   (used to absolutize relative links)
  label     human label for frontmatter; defaults to base_url
"""
import sys, os, re, time, urllib.request, urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from bs4 import BeautifulSoup
from markdownify import markdownify as md

RETRIEVED = "2026-06-14"
UA = {'User-Agent': 'Mozilla/5.0 (ARC Raiders text archival; research)'}
SKIP_SUFFIX = ('.png', '.jpg', '.jpeg', '.gif', '.webp', '.css', '.js')

def fetch(url):
    req = urllib.request.Request(url, headers=UA)
    delay = 2
    for attempt in range(5):
        try:
            return urllib.request.urlopen(req, timeout=60).read()
        except urllib.error.HTTPError as e:
            if e.code == 429 and attempt < 4:
                time.sleep(delay); delay *= 2; continue
            raise

def name_from_url(url):
    path = urllib.parse.urlparse(url).path.lstrip('/')
    path = urllib.parse.unquote(path).replace('+', ' ')
    if not path:
        path = 'index'
    safe = path.replace('/', '__').replace(':', '∶')
    return safe + '.md', path

def process(url, out_dir, base_url, wiki_label):
    low = url.lower()
    if low.endswith(SKIP_SUFFIX):
        return ('skip-asset', url)
    fname, title = name_from_url(url)
    out_path = os.path.join(out_dir, fname)
    if os.path.exists(out_path) and os.path.getsize(out_path) > 0:
        return ('skip', url)
    try:
        html = fetch(url).decode('utf-8', 'replace')
        soup = BeautifulSoup(html, 'html.parser')
        node = soup.find(id='wiki-content-block')
        if node is None:
            return ('error', f"{url}: no content block")
        for t in node.find_all(['script', 'style']):
            t.decompose()
        body = re.sub(r'\n{3,}', '\n\n', md(str(node), heading_style="ATX")).strip()
        # absolutize relative links
        body = re.sub(r'\]\((/[^)]+)', lambda m: '](' + base_url + m.group(1), body)
        if len(body) < 30:
            return ('error', f"{url}: empty content")
        fm = (f"---\ntitle: {title}\nsource: {url}\nwiki: {wiki_label}\n"
              f"retrieved: {RETRIEVED}\n---\n\n# {title}\n\n{body}\n")
        with open(out_path, 'w', encoding='utf-8') as f:
            f.write(fm)
        return ('ok', url)
    except Exception as e:
        return ('error', f"{url}: {type(e).__name__} {e}")

def main():
    urls_file, out_dir, base_url = sys.argv[1:4]
    wiki_label = sys.argv[4] if len(sys.argv) > 4 else base_url
    base_url = base_url.rstrip('/')
    os.makedirs(out_dir, exist_ok=True)
    urls = [u for u in open(urls_file, encoding='utf-8').read().splitlines() if u.strip().startswith('http')]
    counts = {'ok': 0, 'skip': 0, 'skip-asset': 0, 'error': 0}
    errors = []
    with ThreadPoolExecutor(max_workers=6) as ex:
        futs = {ex.submit(process, u, out_dir, base_url, wiki_label): u for u in urls}
        for i, fut in enumerate(as_completed(futs), 1):
            status, info = fut.result()
            counts[status] += 1
            if status == 'error':
                errors.append(info)
            if i % 50 == 0:
                print(f"[fextralife] {i}/{len(urls)} ok={counts['ok']} skip={counts['skip']} err={counts['error']}", flush=True)
    with open(os.path.join(out_dir, '_fetch.log'), 'w', encoding='utf-8') as f:
        f.write(f"Fetched {wiki_label} on {RETRIEVED}\n")
        f.write(f"total={len(urls)} ok={counts['ok']} skip={counts['skip']} "
                f"skip-asset={counts['skip-asset']} error={counts['error']}\n\n")
        if errors:
            f.write("ERRORS:\n" + "\n".join(errors) + "\n")
    print(f"DONE [fextralife] {counts}", flush=True)

if __name__ == '__main__':
    main()
