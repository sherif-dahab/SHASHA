"""Draws the 1024x1024 app icon: an orange TV with a play triangle on a dark background."""
import sys
from PIL import Image, ImageDraw

S = 1024
out = sys.argv[1]

img = Image.new("RGB", (S, S), (24, 24, 28))
d = ImageDraw.Draw(img)

# soft vertical gradient
for y in range(S):
    t = y / S
    c = (int(30 + 10 * t), int(30 + 4 * t), int(36 - 6 * t))
    d.line([(0, y), (S, y)], fill=c)

orange = (255, 136, 0)
# TV body
d.rounded_rectangle([170, 250, 854, 700], radius=70, fill=orange)
d.rounded_rectangle([215, 295, 809, 655], radius=40, fill=(24, 24, 28))
# stand
d.rounded_rectangle([462, 700, 562, 790], radius=10, fill=orange)
d.rounded_rectangle([340, 770, 684, 820], radius=25, fill=orange)
# play triangle
d.polygon([(450, 380), (450, 570), (610, 475)], fill=orange)

img.save(out)
