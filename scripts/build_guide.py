#!/usr/bin/env python3
"""Makes the web pages of the user guide from docs/GUIDE.md and docs/GUIDE_TW.md.

Run it after changing a guide, docs/site.css or docs/site.js. With --check it changes nothing and fails if a page is out of date.
It knows only the Markdown the guides use: headings, paragraphs, lists, tables, code, bold and links.
"""
import hashlib
import html
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = "https://github.com/alandevc8763/Bolt"
SITE = "https://alandevc8763.github.io/Bolt/"
CJK = r"[\u3000-\u9fff\uff00-\uffef]"
WIDE = {",": "，", ";": "；", ":": "：", "?": "？"}


def prose(text):
    """Escapes text, with full-width punctuation beside Chinese."""
    text = re.sub(rf"(?<={CJK})[,;:?]|[,;:?](?={CJK})", lambda m: WIDE[m[0]], text)
    return html.escape(text, quote=False).replace("&lt;kbd&gt;", "<kbd>").replace("&lt;/kbd&gt;", "</kbd>")


def keys(text):
    """Shortcuts such as ⌘⇧K look like keys."""
    return re.sub(r"[⌘⌥⇧]+(?:1–9|[A-Z=\[\],]|-(?!\w))", r"<kbd>\g<0></kbd>", text)


def versioned(name):
    """The address changes with the file, so browsers never pair a new page with an old copy of it."""
    return f"{name}?v={hashlib.sha256((ROOT / 'docs' / name).read_bytes()).hexdigest()[:8]}"


def target(url):
    if re.match(r"https?://|#", url):
        return url
    if url.startswith("../"):
        return f"{REPO}/blob/main/{url[3:]}"
    raise SystemExit(f"build_guide.py: unexpected link {url}")


def inline(text):
    out = []
    for part in re.split(r"(`[^`]+`)", text):
        if part.startswith("`") and len(part) > 2:
            out.append(f"<code>{html.escape(part[1:-1], quote=False)}</code>")
        else:
            if out and re.search(CJK, text): # also right after code
                part = re.sub(r"^[,;:](?=\S|$)", lambda m: WIDE[m[0]], part)
            part = keys(prose(part))
            part = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", lambda m: f'<a href="{target(m[2])}">{m[1]}</a>', part)
            out.append(part)
    return re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", "".join(out)) # may contain code


def slug(text):
    """The same anchors as on GitHub."""
    return re.sub(r"[^\w\- ]", "", text.replace("`", "").lower()).strip().replace(" ", "-")


def cells(line):
    return [inline(c.strip()) for c in line.strip().strip("|").split("|")]


def join(lines):
    return re.sub(rf"(?<={CJK})\n(?={CJK})", "", "\n".join(lines)).replace("\n", " ")


def convert(source):
    lines, out, heads, i = source.splitlines(), [], [], 0
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
        elif line.startswith("```"):
            end = lines.index("```", i + 1)
            out.append(f"<pre><code>{html.escape(chr(10).join(lines[i + 1:end]), quote=False)}</code></pre>")
            i = end + 1
        elif m := re.match(r"(#{1,3}) (.+)", line):
            level, name = len(m[1]), slug(m[2])
            if level > 1:
                heads.append((level, name, inline(m[2])))
                out.append(f'<h{level} id="{name}"><a href="#{name}">{inline(m[2])}</a></h{level}>')
            i += 1
        elif line.startswith("|"):
            end = i
            while end < len(lines) and lines[end].startswith("|"):
                end += 1
            head = "".join(f"<th>{c}</th>" for c in cells(line))
            if cells(line)[0] in ("Keys", "按鍵"):
                lines[i + 2:end] = [re.sub(r"^\| (Tab|Enter) ", r"| <kbd>\1</kbd> ", x) for x in lines[i + 2:end]]
            body = "\n".join("<tr>" + "".join(f"<td>{c}</td>" for c in cells(r)) + "</tr>" for r in lines[i + 2:end])
            out.append(f'<div class="table"><table>\n<thead><tr>{head}</tr></thead>\n<tbody>\n{body}\n</tbody>\n</table></div>')
            i = end
        elif line.startswith("- "):
            items = []
            while i < len(lines) and (lines[i].startswith("- ") or lines[i].startswith("  ")):
                if lines[i].startswith("- "):
                    items.append([lines[i][2:]])
                else:
                    items[-1].append(lines[i].strip())
                i += 1
            out.append("<ul>\n" + "\n".join(f"<li>{inline(join(x))}</li>" for x in items) + "\n</ul>")
        else:
            end = i
            while end < len(lines) and lines[end].strip() and not re.match(r"#|\||- |```", lines[end]):
                end += 1
            if end == i:
                raise SystemExit(f"build_guide.py: cannot read line {i + 1}: {line}")
            text = join(lines[i:end])
            if not re.match(r"\[(English|繁體中文)\]\(GUIDE", text): # the page has its own links
                out.append(f"<p>{inline(text)}</p>")
            i = end
    return "\n".join(out), heads


def page(source_name, language):
    zh = language == "zh-Hant"
    t = lambda en, tw: tw if zh else en
    up = "../../" if zh else "../"
    path = t("guide/", "zh-Hant/guide/")
    body, heads = convert((ROOT / "docs" / source_name).read_text(encoding="utf-8"))
    contents = "\n".join(f'          <li class="l{level}"><a href="#{name}">{title}</a></li>' for level, name, title in heads)
    title = t("Bolt Guide", "Bolt 使用說明")
    description = t("Every feature of Bolt, all shortcuts and the script functions.", "Bolt 的所有功能、快捷鍵和腳本用法。")
    return path + "index.html", f"""<!DOCTYPE html>
<!-- Made by scripts/build_guide.py from docs/{source_name}. Change that file instead. -->
<html lang="{language}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{title}</title>
  <meta name="description" content="{description}">
  <link rel="canonical" href="{SITE}{path}">
  <link rel="alternate" hreflang="en" href="{SITE}guide/">
  <link rel="alternate" hreflang="zh-Hant" href="{SITE}zh-Hant/guide/">
  <link rel="icon" href="{up}img/icon.png">
  <link rel="stylesheet" href="{up}{versioned("site.css")}">
  <meta name="theme-color" content="#0e1014">
  <meta property="og:title" content="{title}">
  <meta property="og:description" content="{description}">
  <meta property="og:url" content="{SITE}{path}">
  <meta property="og:image" content="{SITE}img/vault-{language}.png">
</head>
<body>
  <header>
    <div class="wrap">
      <a class="name" href="../"><img src="{up}img/icon.png" width="34" height="34" alt="">Bolt</a>
      <a class="wide" href="../#install">{t("Install", "安裝")}</a>
      <a href="{REPO}">GitHub</a>
      <a href="{t("../zh-Hant/guide/", "../../guide/")}" lang="{t("zh-Hant", "en")}" data-language="{t("zh-Hant", "en")}">{t("繁體中文", "English")}</a>
    </div>
  </header>

  <div class="wrap guide">
    <nav aria-label="{t("Contents", "目錄")}">
      <details open>
        <summary>{t("Contents", "目錄")}</summary>
        <ul>
{contents}
        </ul>
      </details>
    </nav>
    <main>
<h1>{title}</h1>
{body}
    </main>
  </div>

  <footer>
    <div class="wrap">
      <span>Bolt</span>
      <a href="{REPO}/blob/main/docs/{source_name}">{t("Source of this page", "這一頁的原始檔")}</a>
      <a href="{REPO}/issues">{t("Report a problem", "回報問題")}</a>
    </div>
  </footer>
  <script src="{up}{versioned("site.js")}"></script>
</body>
</html>
"""


def main():
    stale = []
    pages = [page("GUIDE.md", "en"), page("GUIDE_TW.md", "zh-Hant")]
    for name in ("index.html", "zh-Hant/index.html"): # written by hand, except for these addresses
        text = (ROOT / "docs" / name).read_text(encoding="utf-8")
        pages.append((name, re.sub(r"(site\.(?:css|js))(?:\?v=\w+)?(?=\")", lambda m: versioned(m[1]), text)))
    for name, text in pages:
        file = ROOT / "docs" / name
        if file.exists() and file.read_text(encoding="utf-8") == text:
            continue
        stale.append(f"docs/{name}")
        if "--check" not in sys.argv:
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text, encoding="utf-8")
    if stale and "--check" in sys.argv:
        raise SystemExit(f"Out of date: {', '.join(stale)}. Run python3 scripts/build_guide.py")
    print("Web pages:", ", ".join(stale) + " written" if stale else "up to date")


main()
