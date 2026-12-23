#!/usr/bin/env python3
"""
Build report/report.html (printable A4, images inlined) from report/report.md.

    python3 report/build_report.py        # or: bash report/build.sh

Then: Chrome -> open report.html -> Ctrl+P -> Save as PDF.
"""
from pathlib import Path
import base64
import io
import mimetypes
import re
import sys

try:
    from PIL import Image
except ImportError:
    Image = None

try:
    import markdown
except ImportError:
    sys.exit("python3-markdown is required: sudo apt-get install -y python3-markdown")

HERE = Path(__file__).resolve().parent
SRC = HERE / "report.md"
OUT = HERE / "report.html"
MAX_W = 1280   # px width for inlined screenshots

html = markdown.markdown(
    SRC.read_text(encoding="utf-8"),
    extensions=["tables", "fenced_code", "sane_lists", "attr_list", "toc"],
    extension_configs={"toc": {"permalink": False}},
)

# 1) image paragraph -> figure with caption (alt text)
html = re.sub(
    r'<p><img alt="([^"]*)" src="([^"]+)" /></p>',
    r'<figure><img alt="\1" src="\2" /><figcaption>\1</figcaption></figure>',
    html,
)

# 2) group consecutive figures two per row so the report stays compact
parts = re.split(r'(<figure>.*?</figure>)', html, flags=re.DOTALL)
out, pending = [], []
for chunk in parts:
    if chunk.startswith("<figure>"):
        pending.append(chunk)
        if len(pending) == 2:
            out.append('<div class="figrow">' + "".join(pending) + "</div>")
            pending = []
    elif chunk.strip() == "":
        out.append(chunk)
    else:
        if pending:
            out.extend(pending)
            pending = []
        out.append(chunk)
out.extend(pending)
html = "".join(out)


# 3) inline every local image as a data URI (single portable file; docx embeds them too)
def inline_images(text: str) -> str:
    def repl(m: re.Match) -> str:
        src = m.group(1)
        if src.startswith(("http://", "https://", "data:")):
            return m.group(0)
        path = (HERE / src).resolve()
        if not path.is_file():
            print(f"  ! missing image: {src}", file=sys.stderr)
            return m.group(0)
        mime = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        raw = path.read_bytes()
        if Image is not None and path.suffix.lower() in (".png", ".jpg", ".jpeg"):
            # downscale screenshots so report.html / .docx stay a few MB, not tens of MB
            try:
                im = Image.open(io.BytesIO(raw)).convert("RGB")
                if im.width > MAX_W:
                    im = im.resize((MAX_W, round(im.height * MAX_W / im.width)), Image.LANCZOS)
                buf = io.BytesIO()
                im.save(buf, "JPEG", quality=82, optimize=True)
                data = base64.b64encode(buf.getvalue()).decode("ascii")
                return f'src="data:image/jpeg;base64,{data}"'
            except Exception as exc:  # fall back to the original bytes
                print(f"  ! could not downscale {src}: {exc}", file=sys.stderr)
        data = base64.b64encode(raw).decode("ascii")
        return f'src="data:{mime};base64,{data}"'

    return re.sub(r'src="([^"]+)"', repl, text)


html = inline_images(html)

# the metadata table at the top has no header row
html = html.replace("<table>", '<table class="cover-meta">', 1)

CSS = """
@page { size: A4; margin: 9mm 10mm 11mm 10mm; }
* { box-sizing: border-box; }
html { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
body {
  font-family: "DejaVu Sans", "Liberation Sans", system-ui, -apple-system, "Segoe UI", sans-serif;
  font-size: 8.6pt; line-height: 1.32; color: #111827; margin: 0; padding: 0;
}
h1 { font-size: 15.5pt; line-height: 1.15; margin: 0 0 4pt; color: #0f172a; }
h2 { font-size: 11pt; margin: 9pt 0 3pt; padding-bottom: 2pt; border-bottom: 1.2pt solid #cbd5e1;
     color: #0f172a; break-after: avoid; }
h3 { font-size: 9.6pt; margin: 6pt 0 2pt; color: #1e293b; break-after: avoid; }
p { margin: 0 0 4.5pt; }
code { font-family: "DejaVu Sans Mono", "Liberation Mono", ui-monospace, monospace; font-size: 7.9pt;
       background: #f1f5f9; border: 0.5pt solid #e2e8f0; border-radius: 2pt; padding: 0 2pt; color: #0f172a; }
pre { background: #f8fafc; border: 0.6pt solid #cbd5e1; border-left: 2.5pt solid #2563eb;
      border-radius: 3pt; padding: 3.5pt 5pt; margin: 0 0 4.5pt; overflow: visible;
      white-space: pre-wrap; word-break: break-word; break-inside: avoid; }
pre code { background: none; border: none; padding: 0; font-size: 7.1pt; line-height: 1.25; color: #0f172a; }
table { width: 100%; border-collapse: collapse; margin: 0 0 5pt; font-size: 7.4pt; break-inside: avoid; }
th, td { border: 0.5pt solid #cbd5e1; padding: 2.2pt 3.6pt; text-align: left; vertical-align: top; }
th { background: #eff6ff; font-weight: 600; color: #1e3a8a; }
tr:nth-child(even) td { background: #f8fafc; }
img { max-width: 100%; height: auto; border: 0.6pt solid #cbd5e1; border-radius: 2.5pt; }
figure { margin: 4pt 0 6pt; break-inside: avoid; text-align: center; }
figure img { max-height: 42mm; }
figcaption { font-size: 6.9pt; color: #475569; margin-top: 2pt; font-style: italic; line-height: 1.25; }
.figrow { display: grid; grid-template-columns: 1fr 1fr; gap: 4pt 7pt; margin: 3pt 0 7pt; break-inside: avoid; }
.figrow figure { margin: 0; }
.figrow figcaption { min-height: 0; }
blockquote { margin: 0 0 6pt; padding: 4pt 8pt; background: #fffbeb; border-left: 2.5pt solid #f59e0b; color: #78350f; }
ul, ol { margin: 0 0 5pt; padding-left: 14pt; }
li { margin: 1.5pt 0; }
hr { border: none; border-top: 0.6pt solid #e2e8f0; margin: 8pt 0; }
strong { color: #0f172a; }
"""

HTML = f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>DevOps Deployment of a Simple Web Application on a Hardened Ubuntu Server</title>
<style>{CSS}</style>
</head>
<body>
{html}
</body>
</html>
"""

OUT.write_text(HTML, encoding="utf-8")
print(f"wrote {OUT} ({OUT.stat().st_size // 1024} KB, {HTML.count('<figure>')} figures)")
