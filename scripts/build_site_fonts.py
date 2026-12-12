#!/usr/bin/env python3
"""Subset the two Noto CJK variable fonts to the characters used by site/index.html.

Output: site/assets/fonts/serif.woff2, site/assets/fonts/sans.woff2
Run from the repository root: python scripts/build_site_fonts.py
"""

from __future__ import annotations

import subprocess
import sys
import tempfile
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HTML = ROOT / "site" / "index.html"
OUT = ROOT / "site" / "assets" / "fonts"
SERIF = Path(r"C:\Windows\Fonts\NotoSerifSC-VF.ttf")
SANS = Path(r"C:\Windows\Fonts\NotoSansSC-VF.ttf")

EXTRA = (
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    " .,:;!?'\"()[]{}<>/\\|-–—_+=*&%#@~`^$"
    "，。、；：！？“”‘’（）《》【】〈〉「」『』…·×←→↑↓▲▼■□●○"
)


class TextCollector(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.parts: list[str] = []
        self.skip = 0

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag in {"script", "style"}:
            self.skip += 1
        for name, value in attrs:
            if value and name in {"alt", "title", "aria-label", "content", "data-title", "data-line"}:
                self.parts.append(value)

    def handle_endtag(self, tag: str) -> None:
        if tag in {"script", "style"} and self.skip:
            self.skip -= 1

    def handle_data(self, data: str) -> None:
        if not self.skip:
            self.parts.append(data)


def main() -> None:
    collector = TextCollector()
    collector.feed(HTML.read_text(encoding="utf-8"))
    text = "".join(collector.parts) + EXTRA
    chars = "".join(sorted({ch for ch in text if not ch.isspace() or ch == " "}))
    # Keep a space glyph; drop other control characters.
    chars = "".join(ch for ch in chars if ch.isprintable() or ch == " ")

    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".txt", delete=False) as handle:
        handle.write(chars)
        chars_path = Path(handle.name)

    print(f"{len(chars)} unique characters")
    for source, target in ((SERIF, OUT / "serif.woff2"), (SANS, OUT / "sans.woff2")):
        if not source.is_file():
            print(f"missing font: {source}", file=sys.stderr)
            continue
        subprocess.run(
            [
                sys.executable,
                "-m",
                "fontTools.subset",
                str(source),
                f"--text-file={chars_path}",
                "--flavor=woff2",
                "--layout-features=*",
                "--no-hinting",
                f"--output-file={target}",
            ],
            check=True,
        )
        print(f"{target.relative_to(ROOT)}  {target.stat().st_size / 1024:.0f} KB")

    chars_path.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
