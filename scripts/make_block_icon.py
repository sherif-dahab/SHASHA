"""Draws the 1024x1024 Shasha Block icon: an orange shield with a slash on a dark background."""
import sys
from PIL import Image, ImageDraw

S = 1024
img = Image.new("RGB", (S, S), (26, 26, 30))
d = ImageDraw.Draw(img)
orange = (255, 136, 0)
dark = (26, 26, 30)

# shield
d.polygon([(512, 150), (830, 260), (800, 560), (512, 880), (224, 560), (194, 260)], fill=orange)
d.polygon([(512, 215), (765, 302), (740, 545), (512, 800), (284, 545), (259, 302)], fill=dark)
# "no" sign inside
d.ellipse([352, 330, 672, 650], outline=orange, width=48)
d.line([(410, 595), (614, 385)], fill=orange, width=48)

img.save(sys.argv[1])
for extra in sys.argv[2:]:  # "path:size" for smaller copies
    path, size = extra.rsplit(":", 1)
    img.resize((int(size), int(size)), Image.LANCZOS).save(path)
