#!/usr/bin/env bash
# Rebuild report/report.html (portable, images inlined) and report/report.docx from report.md.
# For the PDF use Chrome: open report.html -> Ctrl+P -> Save as PDF (A4, margins default).
set -Eeuo pipefail
cd "$(dirname "$0")"

python3 build_report.py

if command -v libreoffice >/dev/null 2>&1; then
  echo "converting to docx ..."
  rm -f report.docx
  libreoffice --headless --convert-to docx:"MS Word 2007 XML" report.html --outdir . >/dev/null 2>&1 \
    && echo "wrote report.docx" \
    || echo "docx conversion failed (report.html is still valid)"
else
  echo "libreoffice not found - skipped docx"
fi

echo
echo "outputs:"
ls -lh report.md report.html report.docx 2>/dev/null | awk '{printf "  %-14s %s\n", $9, $5}'
