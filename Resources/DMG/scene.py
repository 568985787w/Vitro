"""scene.py <out.json> <glow-rainbow.png> <glow-vitro.png>: the disk image window's background as a Vitro scene.

Prism.icon's own groups and assets, smaller, between the two icons Finder draws (128 pt at (160, 200) and (480, 200) in a
640 x 400 pt window, here @2x): the white beam starts behind Vitro, the rainbow ends behind Applications. Under them,
a glow in Vitro's own colours and a rainbow one. A scene stores absolute paths, so it is written for this checkout.
"""
import json, os, sys, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'Prism.icon')
OUT, GLOW, GLOW_VITRO = (os.path.abspath(p) for p in sys.argv[1:4])
W, H = 1280, 800
K = 0.5                                  # Prism.icon's 1024-unit artwork, in canvas pixels
LX = 640 + K * (512 - 514.5)             # where the artwork's centre goes: the prism centred across


def beam_y(x0, y0, x1, y1, px):
    """Where a beam (a line in artwork units) crosses canvas x px, in artwork units."""
    ax = 512 + (px - LX) / K
    return y0 + (y1 - y0) * (ax - x0) / (x1 - x0)


# Height: the white beam at the Vitro icon's right edge and the rainbow's middle at the folder's left edge, about y 400.
white = beam_y(-132, 588.5, 421.85, 447.3, 320 + 103)
rainbow = (beam_y(590.3, 422.6, 1156, 529.8, 870) + beam_y(620.7, 475.2, 1156, 612.9, 870)) / 2
LY = 400 - K * ((white + rainbow) / 2 - 512)

BLEND = {'normal': 0, 'multiply': 1, 'screen': 2, 'overlay': 3, 'darken': 4, 'lighten': 5, 'plus-darker': 26, 'plus-lighter': 27}
SHADOW = {'layer-color': 2, 'none': 0}
WHITE = {"r": 1, "g": 1, "b": 1, "a": 1}
GREY = {"r": 0.75, "g": 0.75, "b": 0.78, "a": 1}


def uid():
    return str(uuid.uuid4()).upper()


def image(name, path, glass, opacity, x, y, size, scale):
    return {"blendMode": 0, "fill": {"color": WHITE, "color2": GREY, "imagePath": "", "kind": "automatic"}, "fontSize": 220,
            "fontWeight": 6, "glass": glass, "height": size[1], "id": uid(), "kind": "image", "name": name, "opacity": opacity,
            "path": path, "radius": 100, "scale": scale, "text": "Glass", "visible": True, "width": size[0], "x": x, "y": y}


def group(o, layers):
    """A group with an icon.json group's settings."""
    r, t, s = o.get("refractivity") or {}, o.get("translucency") or {}, o.get("shadow") or {}
    return {"blendMode": BLEND.get(o.get("blend-mode", "normal"), 0), "blur": o.get("blur-material") or 0.5,
            "blurOn": o.get("blur-material") is not None, "id": uid(), "individualLighting": o.get("lighting") != "combined",
            "name": o.get("name", "Group"), "opacity": o.get("opacity", 1), "refractionOn": bool(r.get("enabled")),
            "refractionStrength": r.get("strength", 0.5), "refractionHeight": r.get("depth", 0), "scale": 1,
            "shadow": SHADOW.get(s.get("kind"), 3), "shadowOpacity": s.get("opacity", 0.5),
            "specular": 1 if o.get("specular", True) is True else 0, "translucencyOn": t.get("enabled", True),
            "translucency": t.get("value", 0.3), "visible": not o.get("hidden", False), "x": 0, "y": 0, "layers": layers}


icon = json.load(open(os.path.join(SRC, 'icon.json')))
glows = group({"name": "Glow", "blend-mode": "screen", "shadow": {"kind": "none"}, "translucency": {"enabled": False},
               "specular": False},
              [image("Rainbow Glow", GLOW, False, 0.9, W / 2, H / 2, (W, H), 1),
               image("Vitro Glow", GLOW_VITRO, False, 0.9, W / 2, H / 2, (W, H), 1)])
groups = [glows] + [group(o, [image(l.get("name", "Layer"), os.path.join(SRC, 'Assets', l["image-name"]), l.get("glass", True),
                                    l.get("opacity", 1), LX, LY, (1024, 1024), K) for l in reversed(o["layers"])])
                    for o in reversed(icon["groups"])]   # icon.json lists groups and layers top first
scene = {"appearance": "default", "canvasWidth": W, "canvasHeight": H, "generation": 27, "lightAngle": 0, "lightIntensity": 1,
         "steps": 2040, "background": {"color": WHITE, "color2": GREY, "imagePath": "", "kind": "systemDark"}, "groups": groups}
json.dump(scene, open(OUT, 'w'), indent=1)
