# Principles: what to draw and what to leave out

These principles summarize the HIG, Apple's WWDC sessions and the structure of Apple's own icons. The items under "What the HIG advises against" carry the most weight; the rest are recommendations. When a design departs from a recommendation deliberately, help it succeed.

## Start with an idea

- **One core metaphor.** Away from the computer, decide what the app is about and how people will recognize it, then express it with one concrete object or symbol. Write it as a sentence: this object stands for this purpose. [WWDC26] [WWDC25]
- **One subject.** An icon communicates one idea. Several competing ideas mean the concept is not settled yet. [HIG]
- **Simplify until the subject is just recognizable.** A piano app needs neither 88 keys nor a single key; a few black and white keys are enough. After each removal, ask whether the subject still reads. [WWDC26]
- **Recognition comes from shape and value.** An icon that still reads in grayscale and at small sizes has a strong silhouette. The same quality makes it accessible to people with color vision deficiencies and keeps it stable in the clear and tinted appearances. [HIG] [WWDC26]
- **Stay consistent across platforms.** An app uses the same design on iOS, iPadOS, macOS and watchOS, with adjustments for each platform's shape. [HIG]
- **Don't reproduce the app's interface.** A screenshot or a copy of an interface element is not a metaphor. [HIG] [WWDC26]

## How to draw

- **Filled, overlapping shapes.** Liquid Glass reads best on solid shapes. Thin lines and outlined shapes look weak and are hard to read in the clear and tinted appearances. [HIG]
- **A frontal, flat view.** Avoid realistic 3D rendering and strong perspective; they compete with the system's material. Let layering, glass, highlights and shadows provide depth. When perspective stays, it should serve a clear focal point. [WWDC25]
- **Heavier lines and rounded corners.** Increase line weights for elements that use Liquid Glass, and soften sharp corners so highlights travel smoothly along edges. [HIG] [WWDC25]
- **Clearly defined edges.** Avoid feathered or blurred edges. Vary opacity to create depth. [HIG]
- **No baked-in effects.** Leave out drop shadows, bevels, glows, blurs and specular highlights in the artwork. The system renders these dynamically for each appearance and lighting condition; baked effects conflict with them, especially in the dark, clear and tinted appearances. Use group properties instead, as described in `materials.md`. [HIG] [WWDC25]
- **Don't imitate system glass in a design tool.** Design tools use a different glass model and cannot match the system rendering. [WWDC26]
- **Backgrounds.** Use a solid color or a soft light-to-dark gradient that follows the system's lighting direction. Prefer the system light and system dark backgrounds, which adapt to each appearance. Avoid flat pure black or pure white. An imported background must be full-bleed and opaque. Colorful backgrounds give a stronger contrast between the light and dark appearances. On watchOS, avoid black backgrounds. [HIG] [WWDC25]

## What the HIG advises against

When one of these appears, explain the guideline and its reason clearly and suggest an alternative. The licensing items depend on terms the person needs to know; once they do, the decision is theirs.

- **Text**, unless it is essential to the brand. Words are unreadable at small sizes and can't be localized. [HIG]
- **Photos, screenshots and replicas of interface elements.** They are too detailed and break at small sizes and in the mono appearances. [HIG]
- **Replicas of Apple hardware.** [HIG]
- **SF Symbols**, or images confusingly similar to them. The license prohibits their use in app icons, logos and other trademarked uses. Draw an original shape instead. [HIG]
- **Artwork taken from other apps' icons**, including imported system icons.

## A typical strong icon

- One large, simple subject in the center, filling roughly 60 to 80 percent of the canvas.
- Two to four main colors, with clear value contrast between the subject and the background.
- Two to four groups: background elements, the subject, foreground details, and optionally highlights or patches.
- Legible without color: in grayscale, the subject separates from the background and its own parts separate from each other.

## Working with the person

- Offer two or three directions as quick sketches and explain the metaphor behind each. Placeholder shapes, including SF Symbols, are acceptable in sketches when they are clearly marked as placeholders.
- When someone brings their own design, build on it. Point out anything that conflicts with the HIG, a license or what Icon Composer can render, explain the trade-off once, offer an alternative if there is one, and continue with their choice.
