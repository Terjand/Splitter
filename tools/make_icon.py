# Draws media/icon.png (the Wago/GitHub project icon). Usage: python3 tools/make_icon.py media/icon.png
import sys
from PIL import Image, ImageDraw, ImageFilter

S = 2048
OUT = 512
ACCENT = (12, 210, 157)
GOLD = (236, 190, 92)
BG = (18, 15, 12)

img = Image.new("RGB", (S, S), BG)
glow = Image.new("L", (S, S), 0)
ImageDraw.Draw(glow).ellipse((S*0.12, S*0.12, S*0.88, S*0.88), fill=70)
glow = glow.filter(ImageFilter.GaussianBlur(S * 0.12))
img = Image.composite(Image.new("RGB", (S, S), (26, 60, 48)), img, glow)
u = S / 100.0

def coin_half(side):
    """A coin cut in half: draw the full coin on a layer, keep one half."""
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    cx, cy, R = 50*u, 50*u, 30*u
    d.ellipse((cx-R, cy-R, cx+R, cy+R), fill=GOLD)
    r2 = R - 5*u
    d.ellipse((cx-r2, cy-r2, cx+r2, cy+r2), outline=(150, 110, 40), width=int(2.2*u))
    # a "g"-free mark: small diamond in the middle
    m = 7*u
    d.polygon([(cx, cy-m), (cx+m*0.75, cy), (cx, cy+m), (cx-m*0.75, cy)], fill=(150, 110, 40))
    mask = Image.new("L", (S, S), 0)
    md = ImageDraw.Draw(mask)
    if side == "left":
        md.rectangle((0, 0, cx - 0.5*u, S), fill=255)
    else:
        md.rectangle((cx + 0.5*u, 0, S, S), fill=255)
    layer.putalpha(Image.composite(layer.getchannel("A"), Image.new("L", (S, S), 0), mask))
    return layer

left = coin_half("left")
right = coin_half("right")
img = img.convert("RGBA")
img.alpha_composite(left, (int(-5*u), int(-2*u)))
img.alpha_composite(right, (int(5*u), int(2*u)))

# teal split line through the gap
d = ImageDraw.Draw(img)
d.rectangle((50*u - 1.1*u, 14*u, 50*u + 1.1*u, 86*u), fill=ACCENT)

img.convert("RGB").resize((OUT, OUT), Image.LANCZOS).save(sys.argv[1] if len(sys.argv) > 1 else "icon.png")
