# PS Convert icon brief

PS Convert should feel fast, dependable, and useful to video editors. The name in the app and Finder is **PS Convert**. The icon should communicate video conversion at Dock size without relying on small lettering.

## Recommended direction

Use two overlapping, rounded video frames. The rear frame is a quiet outline; the front frame is solid, with a short forward motion cue between them. A small play triangle can be formed by negative space in the front frame. This connects source and finished video in one simple mark, avoiding a generic circular-arrow icon.

Use a deep navy background with a vivid blue-to-teal accent. Keep the frame shapes bold enough to read at 32 px, and leave generous space around them inside the macOS rounded-square silhouette. Make a single-color variant for small menus and accessibility. Do not put “PS” or “MP4” in the icon; those details will disappear at small sizes.

Avoid PlayStation logos, controller buttons, or trade dress. PS Convert is an independent utility, and the icon should be its own visual identity.

## Assets and checks when we design it

Create a vector master, a 1024×1024 icon export, and a macOS app icon asset. Review it in Finder and the Dock at 16, 32, 64, 128, and 256 px, in both light and dark appearance. Then add the icon to `build.sh` and `Info.plist`. The current build uses the system app icon until this design is approved.
