#!/usr/bin/env python3
"""Checks the README, the docs, and the website for things that silently break.

- Every local file the README, docs/, or the site references exists (a renamed or removed screenshot fails).
- Links between headings in the README and docs/ (`file.md#heading`) point at a heading that exists.
- The site's JSON-LD structured data parses, and its FAQ questions and answers match the visible
  FAQ section.
- The version the site and llms.txt state matches MARKETING_VERSION in project.yml.
- Inline scripts match the hashes the Content-Security-Policy in vercel.json allows.
- sitemap.xml is well-formed, and lists each page with a lastmod that matches its dateModified.

External URLs and the site's in-page anchors are skipped. Run from anywhere: `python3 scripts/check-site.py`.
"""
import base64
import hashlib
import html as htmllib
import json
import re
import sys
import xml.dom.minidom
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "site"

# Each document, and the directory its relative paths resolve against. The site is deployed with
# `site/` as its root, so its paths are relative to that folder.
DOCUMENTS = {
    ROOT / "README.md": ROOT,
    **{path: ROOT / "docs" for path in sorted((ROOT / "docs").glob("*.md"))},
    SITE / "index.html": SITE,
    SITE / "404.html": SITE,
    SITE / "install" / "index.html": SITE,
}

LINK_PATTERNS = [
    re.compile(r"\]\(([^)\s]+)"),                  # Markdown links and images: [text](path)
    re.compile(r"""(?:src|href)=["']([^"']+)"""),  # HTML src/href attributes
    re.compile(r"""([^\s",]+) \d+w\b"""),            # HTML srcset candidates
]

# Fenced blocks (``` or ~~~, possibly indented) and inline code: samples, not links or headings.
MARKDOWN_FENCE = re.compile(r"^ *(```|~~~).*?^ *\1[`~]* *$", re.S | re.M)
MARKDOWN_INLINE_CODE = re.compile(r"`[^`\n]+`")

problems = []


def read_document(path: Path) -> str:
    """A document's text; for Markdown, without code."""
    text = path.read_text(encoding="utf-8")
    return MARKDOWN_INLINE_CODE.sub("", MARKDOWN_FENCE.sub("", text)) if path.suffix == ".md" else text


def is_local(ref: str) -> bool:
    return not (re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*:", ref) or ref.startswith(("#", "//")))


# Local links and images.
checked = 0
for document, base in DOCUMENTS.items():
    text = read_document(document)
    for pattern in LINK_PATTERNS:
        for ref in pattern.findall(text):
            path = ref.split("#", 1)[0].split("?", 1)[0]
            if not is_local(ref) or not path:
                continue
            checked += 1
            # The 404 page is served at any depth (/a/b) and the install page at /install, so a relative
            # reference would break there.
            if (document.name == "404.html" or document.parent.name == "install") and not ref.startswith("/"):
                problems.append(f"{document.relative_to(ROOT)}: {ref} must be root-relative (start with /)")
            # Root-relative paths ("/styles.css") resolve against the document's site root.
            if not (base / path.lstrip("/")).exists():
                problems.append(f"{document.relative_to(ROOT)}: missing file {ref}")

# Heading links in the Markdown documents.
def heading_ids(path: Path) -> set:
    """The anchors GitHub gives a document's `#` headings; repeats get -1, -2, and so on."""
    markdown = MARKDOWN_FENCE.sub("", path.read_text(encoding="utf-8"))
    ids = set()
    seen = {}
    for heading in re.findall(r"^#{1,6} +(.+?) *$", markdown, re.M):
        heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading)
        slug = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        ids.add(f"{slug}-{seen[slug]}" if slug in seen else slug)
        seen[slug] = seen.get(slug, 0) + 1
    return ids


for document, base in DOCUMENTS.items():
    if document.suffix != ".md":
        continue
    for ref in LINK_PATTERNS[0].findall(read_document(document)):
        path, _, anchor = ref.partition("#")
        target = base / path if path else document
        if not anchor or re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*:", ref) or target.suffix != ".md" or not target.exists():
            continue
        if anchor not in heading_ids(target):
            problems.append(f"{document.relative_to(ROOT)}: no heading for {ref}")

# Structured data, and the FAQ it repeats.
html = (SITE / "index.html").read_text(encoding="utf-8")
blocks = re.findall(r'<script type="application/ld\+json">(.*?)</script>', html, re.S)
nodes = []
for block in blocks:
    try:
        data = json.loads(block)
        nodes += data.get("@graph", [data])
    except json.JSONDecodeError as error:
        problems.append(f"site/index.html: JSON-LD doesn't parse ({error})")


def plain(fragment: str) -> str:
    """Text of an HTML fragment as the JSON-LD spells it: no tags, single spaces, ⌘ as "Command-"."""
    text = htmllib.unescape(re.sub(r"<[^>]+>", "", fragment))
    return re.sub(r"\s+", " ", text.replace("⌘", "Command-")).strip()


def node_of(kind: str):
    return next((node for node in nodes if node.get("@type") == kind), None)


faq = node_of("FAQPage")
visible = [(plain(q), plain(a)) for q, a in
           re.findall(r"<summary[^>]*>((?:(?!</summary>).)*)</summary>\s*<p>((?:(?!</p>|<summary).)*)</p>", html, re.S)]
if len(visible) != html.count("<summary"):
    problems.append("site/index.html: every visible FAQ answer must be a single <p> right after its <summary>")
if faq is None:
    problems.append("site/index.html: no FAQPage structured data")
else:
    marked_up = [(q.get("name"), (q.get("acceptedAnswer") or {}).get("text")) for q in faq.get("mainEntity", [])]
    if [q for q, _ in marked_up] != [q for q, _ in visible]:
        problems.append("site/index.html: FAQ structured data and the visible FAQ list different questions\n"
                        f"    structured: {[q for q, _ in marked_up]}\n    visible:    {[q for q, _ in visible]}")
    else:
        for (question, structured), (_, shown) in zip(marked_up, visible):
            if structured != shown:
                problems.append(f"site/index.html: FAQ answer to \"{question}\" differs\n"
                                f"    structured: {structured}\n    visible:    {shown}")

# Version: what the site and llms.txt say vs. the app's MARKETING_VERSION.
match = re.search(r'MARKETING_VERSION:\s*"?([^"\s]+)', (ROOT / "project.yml").read_text(encoding="utf-8"))
version = match.group(1) if match else None
if version is None:
    problems.append("project.yml: no MARKETING_VERSION")
app = node_of("SoftwareApplication") or {}
if app.get("softwareVersion") != version:
    problems.append(f"site/index.html: softwareVersion is {app.get('softwareVersion')!r}, project.yml says {version}")
shown_versions = set(re.findall(r"<span data-version>v?([^<]+)</span>", html))
if shown_versions != {version}:
    problems.append(f"site/index.html: visible version {sorted(shown_versions)}, project.yml says {version}")
llms = (SITE / "llms.txt").read_text(encoding="utf-8")
if not re.search(rf"^- Current version: {re.escape(str(version))}\b", llms, re.M):
    problems.append(f"site/llms.txt: no \"Current version: {version}\" line")

# Content-Security-Policy: a browser refuses inline styles, and any inline script whose hash isn't listed.
script_sources = ""
try:
    vercel = json.loads((SITE / "vercel.json").read_text(encoding="utf-8"))
    policy = next(header["value"] for rule in vercel["headers"] for header in rule["headers"]
                  if header["key"] == "Content-Security-Policy")
    script_sources = next(part for part in policy.split(";") if part.split()[:1] == ["script-src"])
except (json.JSONDecodeError, KeyError, StopIteration) as error:
    problems.append(f"site/vercel.json: no readable Content-Security-Policy with a script-src ({error!r})")
for document in DOCUMENTS:
    if document.suffix != ".html":
        continue
    page = document.read_text(encoding="utf-8")
    name = document.relative_to(ROOT)
    for attributes, script in re.findall(r"<script([^>]*)>(.*?)</script>", page, re.S):
        if "src=" in attributes or "application/ld+json" in attributes:
            continue
        digest = base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
        if f"'sha256-{digest}'" not in script_sources:
            problems.append(f"{name}: the script-src in site/vercel.json needs 'sha256-{digest}'")
    if re.search(r"<style|<[^>]+\s(?:style|on[a-z]+)=", page):
        problems.append(f"{name}: inline styles and event handlers are blocked by the Content-Security-Policy")

# Files the stylesheet loads.
for ref in re.findall(r"url\(([^)]+)\)", (SITE / "styles.css").read_text(encoding="utf-8")):
    if not (SITE / ref.strip("\"'")).exists():
        problems.append(f"site/styles.css: missing file {ref}")

# The install page's steps, in its structured data and on the page.
install = (SITE / "install" / "index.html").read_text(encoding="utf-8")
visible_steps = [(plain(name), plain(text)) for name, text in re.findall(r"<h2>(.*?)</h2>\s*<p>(.*?)</p>", install, re.S)]
try:
    graph = json.loads(re.search(r'<script type="application/ld\+json">(.*?)</script>', install, re.S).group(1))["@graph"]
    how_to = next(node for node in graph if node.get("@type") == "HowTo")
    if [(step["name"], step["text"]) for step in how_to["step"]] != visible_steps:
        problems.append("site/install/index.html: HowTo steps differ from the visible steps")
except (AttributeError, json.JSONDecodeError, KeyError, StopIteration) as error:
    problems.append(f"site/install/index.html: no readable HowTo structured data ({error!r})")

# Sitemap.
try:
    sitemap = xml.dom.minidom.parse(str(SITE / "sitemap.xml"))
except Exception as error:  # noqa: BLE001 — any parse failure is the finding
    problems.append(f"site/sitemap.xml: not well-formed ({error})")
else:
    # Each page's address, and the date its structured data says it changed.
    pages = {}
    for page in (SITE / "index.html", SITE / "install" / "index.html"):
        for block in re.findall(r'<script type="application/ld\+json">(.*?)</script>', page.read_text(encoding="utf-8"), re.S):
            try:
                for node in json.loads(block).get("@graph", []):
                    if node.get("@type") == "WebPage":
                        pages[node.get("url")] = node.get("dateModified")
                        if f'<link rel="canonical" href="{node.get("url")}" />' not in page.read_text(encoding="utf-8"):
                            problems.append(f"{page.relative_to(ROOT)}: canonical link isn't {node.get('url')}")
            except json.JSONDecodeError as error:
                problems.append(f"{page.relative_to(ROOT)}: JSON-LD doesn't parse ({error})")
    text_of = lambda url, tag: "".join(node.firstChild.data.strip() for node in url.getElementsByTagName(tag) if node.firstChild)
    listed = {text_of(url, "loc"): text_of(url, "lastmod") for url in sitemap.getElementsByTagName("url")}
    if listed != pages:
        problems.append(f"site/sitemap.xml: pages and lastmod {listed} don't match the pages' dateModified {pages}")

if problems:
    print("Site and README checks failed:")
    for problem in problems:
        print(f"  {problem}")
    sys.exit(1)

print(f"All {checked} local references resolve; structured data, FAQ, version, and sitemap are valid.")
