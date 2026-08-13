#!/usr/bin/env python3
"""Generic static-HTML crawler: URL list -> main content -> Markdown.

Reusable for any static-HTML guide/wiki source, in any language.
Usage: fetch_static.py <out_dir> <wiki_label> <urls_file | -sitemap URL>
"""
import sys, os, re, time, urllib.request, urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from bs4 import BeautifulSoup
from markdownify import markdownify as md

RETRIEVED = "2026-06-19"
UA = {'User-Agent': 'Mozilla/5.0 (ARC Raiders text archival; research)'}
DROP = ['script', 'style', 'nav', 'header', 'footer', 'svg', 'noscript', 'form', 'aside']

def fetch(url):
    delay = 2
    for a in range(5):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code in (429, 502, 503) and a < 4:
                time.sleep(delay); delay *= 2; continue
            raise

def sitemap_urls(sm_url):
    xml = fetch(sm_url).decode('utf-8', 'replace')
    locs = re.findall(r'<loc>([^<]+)</loc>', xml)
    # follow one level of sitemap index
    out = []
    for u in locs:
        if u.endswith('.xml'):
            try:
                out += re.findall(r'<loc>([^<]+)</loc>', fetch(u).decode('utf-8', 'replace'))
            except Exception:
                pass
        else:
            out.append(u)
    return out

def name_from_url(url):
    p = urllib.parse.urlparse(url)
    path = (p.netloc + p.path).rstrip('/')
    path = urllib.parse.unquote(path)
    path = re.sub(r'\.html?$', '', path)
    safe = re.sub(r'[^\w./-]+', '_', path).replace('/', '__')
    return (safe or 'index') + '.md'

def process(url, out_dir, label):
    out_path = os.path.join(out_dir, name_from_url(url))
    if os.path.exists(out_path) and os.path.getsize(out_path) > 0:
        return ('skip', url)
    try:
        soup = BeautifulSoup(fetch(url).decode('utf-8', 'replace'), 'html.parser')
        title = (soup.title.get_text(strip=True) if soup.title else url)
        for t in soup(DROP):
            t.decompose()
        node = soup.find('main') or soup.find('article') or soup.body or soup
        body = md(str(node), heading_style="ATX")
        body = re.sub(r'\]\((/[^)]+)', lambda m: '](' + url.split('/')[0] + '//' + urllib.parse.urlparse(url).netloc + m.group(1), body)
        body = re.sub(r'\n{3,}', '\n\n', body).strip()
        if len(body) < 80:
            return ('error', f"{url}: empty after extract")
        fm = (f"---\ntitle: {title}\nsource: {url}\nsite: {label}\n"
              f"retrieved: {RETRIEVED}\n---\n\n{body}\n")
        with open(out_path, 'w', encoding='utf-8') as f:
            f.write(fm)
        return ('ok', url)
    except Exception as e:
        return ('error', f"{url}: {type(e).__name__} {e}")

def main():
    out_dir, label, src = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(out_dir, exist_ok=True)
    if src == '-sitemap':
        urls = sitemap_urls(sys.argv[4])
    else:
        urls = [u.strip() for u in open(src, encoding='utf-8') if u.strip().startswith('http')]
    urls = sorted(set(urls))
    counts = {'ok': 0, 'skip': 0, 'error': 0}; errors = []
    with ThreadPoolExecutor(max_workers=6) as ex:
        futs = {ex.submit(process, u, out_dir, label): u for u in urls}
        for fut in as_completed(futs):
            s, info = fut.result(); counts[s] += 1
            if s == 'error': errors.append(info)
    with open(os.path.join(out_dir, '_fetch.log'), 'w', encoding='utf-8') as f:
        f.write(f"{label} on {RETRIEVED}\ntotal={len(urls)} {counts}\n\n")
        if errors: f.write("ERRORS:\n" + "\n".join(errors[:100]) + "\n")
    print(f"DONE [{label}] total={len(urls)} {counts}", flush=True)

if __name__ == '__main__':
    main()
