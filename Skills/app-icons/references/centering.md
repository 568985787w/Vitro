# Centering and optical balance

A subject that is geometrically centered doesn't always look centered. Designers call the correction **optical centering** or visual centering: moving an asymmetric shape until it looks balanced rather than until it measures balanced. This file describes common ways to estimate an optical center, how Apple's icons are placed, and a worked example. The methods produce candidate positions; the final choice is made by eye.

## Three centers

For a subject, look at three points on its silhouette, the union of all subject layers drawn as solid black without glass or effects:

- **Bounding-box center:** the middle of the smallest rectangle around the subject.
- **Centroid:** the center of mass of the filled area. It sits nearer the heavier side.
- **Canvas center:** 512, 512.

Placing the bounding-box center on the canvas center is **geometric centering**. Placing the centroid there is **mass centering**. Fitting a shape inside one of the grid's circles, so its corners touch the circle, centers its circumscribed circle; for a regular triangle that is the same as mass centering.

## Ways to estimate an optical center

None of these is a rule; each is a way to get a candidate position to compare by eye.

- **Geometric centering.** The default for symmetric shapes, and often the best choice for asymmetric ones too.
- **A fraction of the way to the centroid.** Move the subject so the canvas center lies between the bounding-box center B and the centroid C: B + t × (C − B). Halfway, t = 0.5, is a common starting point. Moving all the way to the centroid usually overcorrects.
- **A fraction of the way to the convex hull's centroid.** The hull ignores gaps and concavities, so it reflects the outline the eye sees rather than the ink. In a study of an open-source icon set it predicted the designers' placements slightly better than the area centroid, again with a factor around 0.5. [Measured]
- **Blur, then threshold.** Squinting at a shape merges nearby parts and drops fine detail. To imitate it, blur the silhouette with a Gaussian of a few percent of the icon size, threshold it at 50 percent, and take the centroid of the result. Blurring alone doesn't move the centroid, since a symmetric blur preserves the center of mass; the threshold is what removes thin parts and fills small gaps. On the system icons, whose shapes are mostly thick, this gave almost the same point as the area centroid. It differs most for line art and shapes with small separate marks. [Measured]

## How Apple's icons are placed

The silhouettes of 105 system icons from macOS 27 and the iOS 27.2 simulator were measured at 1024 points. For each asymmetric subject, its position is expressed as **t**: 0 when the bounding-box center is on the canvas center, 1 when the centroid is, 0.5 halfway between. [Measured]

| Icon | Subject | t | Shift from geometric centering |
|---|---|---|---|
| Home | House, wide roof over a narrower body | 0.55 | 21 points |
| iCloud+ | Cloud, flat bottom and rounded top | 0.48 | 20 points |
| Weather | Sun behind a cloud | 0.65 | 19 points |
| Music | Note, heavy note heads at the bottom left | 0.80 horizontally | 41 points |
| Batteries | Battery with a terminal on one side | 0.77 horizontally | 13 points |
| App Store | "A" made of three strokes | 0.13 | 6 points |
| Files | Folder with a tab | 0.17 | 3 points |
| AirPort Utility | Wi-Fi arcs | 0.11 | 7 points |
| Passwords | Three keys | 0 | 0 |
| Podcasts | Microphone head on a short stand | 0 | 0 |
| Phone | Diagonal handset | 0 | 0 |
| Voice Memos | Waveform with a playhead | 0 | 0 |
| Magnifier | Lens with a diagonal handle | −0.16 | −8 points |

What the numbers suggest:

- **Most asymmetric subjects are simply centered geometrically.** Keys, a handset, a waveform, a microphone and a magnifier all sit at their bounding-box center even though their mass is far off center.
- **Some solid shapes with clearly lopsided mass move about halfway toward the centroid,** t of 0.5 to 0.8: a house, a cloud, a note, a battery.
- **No single formula explains all of them.** Neither the area centroid, the hull centroid nor a blurred silhouette predicts every placement; each icon was judged individually. Optical centering is a design decision, not a calculation.

## Worked example: an inverted triangle

Vitro's icon is an impossible triangle pointing down. Its silhouette runs from 211 to 892 points vertically, so its bounding-box center is at 552; the wide top edge pulls the centroid up to 473.

| Placement | t | Top margin | Bottom margin | Appearance |
|---|---|---|---|---|
| Fitted inside the largest grid circle, which equals mass centering | 1 | 251 | 92 | Sits too low; the point nearly touches the bottom edge |
| Geometric centering | 0 | 172 | 172 | Looks too high; the heavy top edge dominates |
| **Halfway** | **0.5** | **211** | **132** | Balanced |

The icon uses the halfway position, about 40 points above the circle-fitted position, and no longer touches the grid circle. A grid guides size and alignment; a shape doesn't have to touch its lines. SF Symbols' `play.fill`, a standalone triangle, also sits exactly halfway between its bounding-box center and its centroid. [Measured] [Practice]

## A practical approach

1. Start with geometric centering.
2. If the subject is a solid shape that looks heavy on one side, try t = 0.5 toward the centroid, and perhaps a second value such as 0.3 or 0.7.
3. Render the candidates side by side at large and small sizes, in the watchOS circle if the icon supports watchOS, and pick by eye with the person.
4. When a frame such as a ring or a plate surrounds the subject, center the frame geometrically and balance only the subject inside it.

Vitro doesn't offer an automatic optical-centering command. To measure a silhouette, copy the icon, set every subject layer's fill to black and its glass off, set the document fill to white, hide background groups, render it with `vitro render --generation off`, and compute the bounding box and centroid of the dark pixels.

## Optical size

Shapes of the same width don't look the same size. A circle looks smaller than a square because it has less area near its edges.

- Circular subjects in system icons measure **820 points** across: Photos, Safari, Find My, System Settings, Time Machine, QuickTime Player, Migration Assistant, Fitness and others.
- Rectangular subjects are usually **768 points** wide: Mail, Wallet, Passwords, Files, Mission Control, Print Center.
- Circles are therefore drawn about 7 percent wider than rectangles to look equally large. [Measured]
- Pointed shapes such as triangles and stars carry little area in their points and usually need a larger bounding box still. Vitro's triangle is 784 points wide. [Practice]

## watchOS

The circular mask makes off-center placement more visible. Check the balanced position inside the circle; an asymmetric subject may need its own watchOS position, as described in `composition.md`. [WWDC26]
