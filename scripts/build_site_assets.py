#!/usr/bin/env python3
"""Build the compressed web assets used by site/ and the README poster strip.

Source of truth is the promo library:
  assets/promo/images/posters/*.png   (2160x3840 poster masters, local only)
  assets/promo/images/posters/*.jpg   (release copies, tracked in git)
  assets/promo/images/ui/*.png        (2979x2016 UI captures, local only)

Output:
  site/assets/posters/*.webp          1080x1920
  site/assets/img/editor.webp         1800px wide
  site/assets/img/logo-mark.png       white mark, trimmed
  site/assets/img/logo-word.png       white wordmark, trimmed
  site/assets/img/icon-512.png        store icon
  site/assets/img/favicon-64.png
  site/assets/img/apple-touch-icon.png

Run from the repository root:  python scripts/build_site_assets.py
"""

from __future__ import annotations

from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
POSTER_SRC = ROOT / "assets" / "promo" / "images" / "posters"
UI_SRC = ROOT / "assets" / "promo" / "images" / "ui"
SITE_IMG = ROOT / "site" / "assets" / "img"
SITE_POSTERS = ROOT / "site" / "assets" / "posters"
WORK = ROOT / ".poster_work"

POSTERS = [
    ("poster-01", "PerlumeCut-Poster-01-首页-2160x3840.png"),
    ("poster-02", "PerlumeCut-Poster-02-编辑器-2160x3840.png"),
    ("poster-03", "PerlumeCut-Poster-03-检查器-2160x3840.png"),
    ("poster-04", "PerlumeCut-Poster-04-调色-2160x3840.png"),
    ("poster-05", "PerlumeCut-Poster-05-字幕-2160x3840.png"),
    ("poster-06", "PerlumeCut-Poster-06-遮罩-2160x3840.png"),
    ("poster-07", "PerlumeCut-Poster-07-滤镜-2160x3840.png"),
    ("poster-08", "PerlumeCut-Poster-08-抠像-2160x3840.png"),
    ("poster-09", "PerlumeCut-Poster-09-转场-2160x3840.png"),
    ("poster-10", "PerlumeCut-Poster-10-动画-2160x3840.png"),
    ("poster-11", "PerlumeCut-Poster-11-导出-2160x3840.png"),
    ("poster-12", "PerlumeCut-Poster-12-60帧-2160x3840.png"),
    ("poster-13", "PerlumeCut-Poster-13-通用设置-2160x3840.png"),
    ("poster-14", "PerlumeCut-Poster-14-外观-2160x3840.png"),
    ("poster-15", "PerlumeCut-Poster-15-版本-2160x3840.png"),
    ("poster-aurora", "PerlumeCut-Aurora-01-编辑器-2160x3840.png"),
    ("poster-graffiti", "PerlumeCut-Graffiti-01-编辑器-2160x3840.png"),
    ("poster-graffiti-b", "PerlumeCut-Graffiti-B-01-编辑器-2160x3840.png"),
    ("poster-paper", "PerlumeCut-Paper-01-编辑器-2160x3840.png"),
    ("poster-summer", "PerlumeCut-Summer-01-编辑器-2160x3840.png"),
]


def save_webp(source: Path, target: Path, width: int, quality: int = 85) -> None:
    image = Image.open(source).convert("RGB")
    height = round(image.height * width / image.width)
    image = image.resize((width, height), Image.Resampling.LANCZOS)
    target.parent.mkdir(parents=True, exist_ok=True)
    image.save(target, "WEBP", quality=quality, method=6)
    print(f"{target.relative_to(ROOT)}  {width}x{height}  {target.stat().st_size / 1024:.0f} KB")


def master_or_release(directory: Path, filename: str) -> Path:
    """Prefer the PNG master when it exists locally, else the tracked JPG."""
    png = directory / filename
    if png.exists():
        return png
    jpg = png.with_suffix(".jpg")
    if jpg.exists():
        return jpg
    raise FileNotFoundError(f"missing poster master or release copy: {png} / {jpg}")


def first_existing(*paths: Path) -> Path:
    for path in paths:
        if path.exists():
            return path
    raise FileNotFoundError("none of these sources exist: " + ", ".join(str(p) for p in paths))


def copy_png(source: Path, target: Path) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    image = Image.open(source)
    image.save(target)
    print(f"{target.relative_to(ROOT)}  {image.width}x{image.height}  {target.stat().st_size / 1024:.0f} KB")


def main() -> None:
    for slug, filename in POSTERS:
        save_webp(master_or_release(POSTER_SRC, filename), SITE_POSTERS / f"{slug}.webp", 1080, 84)

    save_webp(
        first_existing(
            UI_SRC / "PerlumeCut-UI-02-编辑器主界面-2979x2016.png",
            ROOT / "docs" / "screenshots" / "02-editor.jpg",
        ),
        SITE_IMG / "editor.webp",
        1800,
        86,
    )
    save_webp(
        first_existing(
            UI_SRC / "PerlumeCut-UI-01-首页-最近工程-2979x2016.png",
            ROOT / "docs" / "screenshots" / "01-home.jpg",
        ),
        SITE_IMG / "home.webp",
        1600,
        86,
    )

    # White identity, trimmed from the poster build. Masters are local-only;
    # skip quietly when the working directory is absent (assets are committed).
    for name, target in (
        ("logo_mark_trim.png", SITE_IMG / "logo-mark.png"),
        ("logo_word_trim.png", SITE_IMG / "logo-word.png"),
    ):
        source = WORK / name
        if source.exists():
            copy_png(source, target)
        else:
            print(f"skip {target.relative_to(ROOT)} (no {source.relative_to(ROOT)})")

    icon = Image.open(ROOT / "AppIcon" / "PerlumeCut-AppIcon-store-1024.png").convert("RGBA")
    icon.resize((512, 512), Image.Resampling.LANCZOS).save(SITE_IMG / "icon-512.png")
    icon.resize((180, 180), Image.Resampling.LANCZOS).save(SITE_IMG / "apple-touch-icon.png")
    icon.resize((64, 64), Image.Resampling.LANCZOS).save(SITE_IMG / "favicon-64.png")
    print("icons written")


if __name__ == "__main__":
    main()
