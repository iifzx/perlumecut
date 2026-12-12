#!/usr/bin/env python3
"""Check that every local href/src in site/index.html resolves."""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "site"
HTML = SITE / "index.html"

pattern = re.compile(r'(?:href|src)="([^"]+)"')
missing = []
for raw in pattern.findall(HTML.read_text(encoding="utf-8")):
    if raw.startswith(("http://", "https://", "#", "mailto:", "data:")):
        continue
    target = (SITE / raw.split("#", 1)[0].split("?", 1)[0]).resolve()
    if not target.exists():
        missing.append(raw)

if missing:
    print("missing:")
    for item in missing:
        print(" ", item)
    sys.exit(1)

print("all local site links resolve")
