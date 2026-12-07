"""Find a kind-coloured clip card on the timeline and print its box.

The lanes are drawn by Slint, so no layout dump can say where a card is: this
reads the pixels instead. `port/tools/keyboard103.ps1` shoots the window, runs
this, and clicks the strip it names - the drop's start time varies with the
pointer, so a fixed x is a coin toss (r103-text2 clicked an empty lane).

    python card.py <shot.png> [text|shape|transition|audio|video]

Prints "x y w h" in physical pixels; nothing when the colour is not there.
"""
import sys

from PIL import Image

# Dark theme marks (ui/theme/dark.slint); the light ones are darker, so each
# entry keeps a range wide enough for both.
MARKS = {
    "text": ((150, 235), (40, 135), (100, 190)),
    "shape": ((80, 180), (150, 235), (190, 255)),
    "transition": ((150, 235), (140, 220), (80, 190)),
    "audio": ((90, 175), (150, 235), (120, 220)),
    "video": ((90, 175), (110, 200), (150, 235)),
}


def main() -> None:
    path = sys.argv[1]
    kind = sys.argv[2] if len(sys.argv) > 2 else "text"
    (r0, r1), (g0, g1), (b0, b1) = MARKS[kind]
    im = Image.open(path).convert("RGB")
    w, h = im.size
    px = im.load()
    left, top, right, bottom = w, h, -1, -1
    for y in range(int(h * 0.72), h, 2):
        for x in range(0, w, 2):
            r, g, b = px[x, y]
            if r0 <= r <= r1 and g0 <= g <= g1 and b0 <= b <= b1:
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
    if right < 0:
        print("none")
        return
    print(f"{left} {top} {right - left + 2} {bottom - top + 2}")


if __name__ == "__main__":
    main()
