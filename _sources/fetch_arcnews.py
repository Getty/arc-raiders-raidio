#!/usr/bin/env python3
"""Fetch all arcraiders.com/news articles (official news + patch notes) as Markdown."""
import sys, os, re, time, urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from bs4 import BeautifulSoup
from markdownify import markdownify as md

RETRIEVED = "2026-06-14"
BASE = "https://arcraiders.com"
UA = {'User-Agent': 'Mozilla/5.0 (ARC Raiders text archival; research)'}

def fetch(url):
    req = urllib.request.Request(url, headers=UA)
    delay = 2
    for attempt in range(5):
        try:
            return urllib.request.urlopen(req, timeout=60).read().decode('utf-8', 'replace')
        except urllib.error.HTTPError as e:
            if e.code == 429 and attempt < 4:
                time.sleep(delay); delay *= 2; continue
            raise

def get_news_urls():
    idx = fetch(BASE + "/news")
    return sorted(set("/news/" + m for m in re.findall(r'/news/([a-z0-9][a-z0-9-]+)', idx)))

def process(path, out_dir):
    slug = path.rsplit('/', 1)[-1]
    out_path = os.path.join(out_dir, slug + '.md')
    if os.path.exists(out_path) and os.path.getsize(out_path) > 0:
        return ('skip', path)
    try:
        html = fetch(BASE + path)
        soup = BeautifulSoup(html, 'html.parser')
        title = (soup.title.get_text(strip=True) if soup.title else slug).replace(' | ARC Raiders', '')
        for t in soup(['script', 'style', 'nav', 'header', 'footer', 'svg', 'button', 'noscript']):
            t.decompose()
        body_node = soup.find('main') or soup.find('article') or soup.body
        body = md(str(body_node), heading_style="ATX", strip=['a'] if False else None)
        body = re.sub(r'\]\((/[^)]+)', lambda m: '](' + BASE + m.group(1), body)
        body = re.sub(r'\n{3,}', '\n\n', body).strip()
        if len(body) < 40:
            return ('error', f"{path}: empty")
        fm = (f"---\ntitle: {title}\nsource: {BASE + path}\nsite: arcraiders.com (official news / patch notes)\n"
              f"retrieved: {RETRIEVED}\n---\n\n{body}\n")
        with open(out_path, 'w', encoding='utf-8') as f:
            f.write(fm)
        return ('ok', path)
    except Exception as e:
        return ('error', f"{path}: {type(e).__name__} {e}")

def main():
    out_dir = sys.argv[1]
    os.makedirs(out_dir, exist_ok=True)
    urls = get_news_urls()
    counts = {'ok': 0, 'skip': 0, 'error': 0}
    errors = []
    with ThreadPoolExecutor(max_workers=6) as ex:
        futs = {ex.submit(process, u, out_dir): u for u in urls}
        for fut in as_completed(futs):
            s, info = fut.result()
            counts[s] += 1
            if s == 'error': errors.append(info)
    with open(os.path.join(out_dir, '_fetch.log'), 'w', encoding='utf-8') as f:
        f.write(f"Fetched arcraiders.com/news on {RETRIEVED}\ntotal={len(urls)} {counts}\n\n")
        if errors: f.write("ERRORS:\n" + "\n".join(errors) + "\n")
    print(f"DONE news total={len(urls)} {counts}", flush=True)

if __name__ == '__main__':
    main()
