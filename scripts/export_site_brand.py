from pathlib import Path

from PIL import Image

root = Path(__file__).resolve().parents[1]
banner = root / ".shots" / "brand" / "banner.png"
og = root / ".shots" / "brand" / "og.png"

banners = root / "assets" / "promo" / "images" / "banners"
banners.mkdir(parents=True, exist_ok=True)

b = Image.open(banner).convert("RGB")
b.save(banners / "PerlumeCut-Banner-01-KeyVisual-2400x1000.png", optimize=True)
b.save(banners / "PerlumeCut-Banner-01-KeyVisual-2400x1000.jpg", quality=92, optimize=True)
b.save(root / "docs" / "screenshots" / "hero-banner.webp", "WEBP", quality=84, method=6)

o = Image.open(og).convert("RGB")
o.save(root / "site" / "assets" / "img" / "og.jpg", quality=90, optimize=True, progressive=True)

pairs = {
    "poster-01": "poster-01-home.webp",
    "poster-02": "poster-02-editor.webp",
    "poster-04": "poster-04-color.webp",
    "poster-11": "poster-11-export.webp",
}
for src, dst in pairs.items():
    img = Image.open(root / "site" / "assets" / "posters" / f"{src}.webp").convert("RGB")
    img.save(root / "docs" / "screenshots" / dst, "WEBP", quality=86, method=6)

for p in [
    banners / "PerlumeCut-Banner-01-KeyVisual-2400x1000.png",
    banners / "PerlumeCut-Banner-01-KeyVisual-2400x1000.jpg",
    root / "docs" / "screenshots" / "hero-banner.webp",
    root / "site" / "assets" / "img" / "og.jpg",
] + [root / "docs" / "screenshots" / name for name in pairs.values()]:
    print(p.relative_to(root), f"{p.stat().st_size / 1024:.0f} KB")
