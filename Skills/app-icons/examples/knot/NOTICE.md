# About the knot example

Everything in this folder was made for this example; it contains no outside artwork.

- **The knot** is a trefoil knot computed from its equations, x = sin t + 2 sin 2t and y = cos t − 2 cos 2t, passing over and under in turn at its crossings. The curve was sampled and written as cubic Bézier paths (`knot.svg`; in the reference, `knot.over.svg` and `knot.under.svg` are its outline cut by Vitro: the parts over at the crossings, and the rest).
- **The gradient image** (`knot.gradient.png`) is the knot's strokes filled with a computed linear gradient, 2048 pixels square; the reference's `knot.gradient.over.png` and `knot.gradient.under.png` are it cut along the same parts.
- **The background** (`gradient.png`) is a computed blend of seven colour points.
- **The patch layers** (`junction-*.png`) and the reference were made by `vitro patch` from the original's Vitro crossings, and `Crossings Before and After.png` is made from ictool's renders of these files.

These files replace an earlier example built on lettering that was not ours to distribute.
