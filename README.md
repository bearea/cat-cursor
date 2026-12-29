<div align="center">

# Cat Cursor for macOS

**A desktop cat that follows your pointer, swats at clicks and naps when you step away.**

**English** · [简体中文](README_CN.md) · [Build from source](#build-from-source) · [Download source ZIP](https://github.com/bearea/cat-cursor/archive/refs/heads/main.zip)

<img src="https://img.shields.io/badge/macOS-14%2B%20(Universal)-050505?style=flat-square&logo=apple&logoColor=E9B53A" alt="macOS 14 and later" />
<img src="https://img.shields.io/badge/Swift-6.0-050505?style=flat-square&logo=swift&logoColor=E9B53A" alt="Swift 6" />
<img src="https://img.shields.io/badge/Dependencies-Zero-050505?style=flat-square" alt="No third-party dependencies" />
<a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-050505?style=flat-square" alt="MIT license" /></a>

<img src="docs/media/hero-demo.gif" alt="A black cat follows the pointer across the desktop and settles down beside it" width="880" />

</div>

## What's new in this fork

**bearea/cat-cursor** is a public fork of [wxwxOk/cat-cursor](https://github.com/wxwxOk/cat-cursor). It keeps all five coats and 17 procedural animations while reducing CPU work and making it easier to see what's under the cat.

| Change | What you'll notice |
| --- | --- |
| Adaptive frame rate | Pointer movement and active animations target 60 fps. With the pointer still, idle and sitting cats draw at 30 fps and sleeping cats at 10 fps. A pointer or animation change triggers an immediate redraw. Pausing stops the animation loop. |
| Metal acceleration | On supported Macs, the GPU computes the outline, depth and shadow for Black and Snow. Patterned coats, dense render grids and effects such as hearts, stars and speech bubbles automatically use Core Graphics. |
| Adjustable opacity | Set **Cat opacity** from 10% to 100%. The default is 80%. The target dot stays at full opacity as you fade the cat. |
| Lightweight mute | Click the speaker next to **Sound effects** to release the audio engine and collapse the individual sound controls. Animations keep playing and your sound selections are saved. |
| Menu bar and settings | The menu bar icon remembers its position. The panel fits the current display and scrolls when needed. If the icon is crowded out, open `CatCursor.app` again to get a separate settings window. |

> **For a quieter desktop**, try Black at 75% size and 70% opacity, set **Target dot** to **Off** and mute sound. Choose **Corner** to keep the cat out of the way while reading.

## Build from source

Use macOS 14 or later with Xcode or Command Line Tools that include Swift 6.0 or later. This fork is distributed as source. These commands build the app locally.

```bash
git clone https://github.com/bearea/cat-cursor.git
cd cat-cursor
./scripts/build-app.sh
open build/CatCursor.app
```

If you downloaded the source ZIP, unzip it, open Terminal in the extracted directory and run the last two commands. The script bundles the icon and sounds and signs the app locally. To keep it in Applications, quit the app and drag `build/CatCursor.app` there.

Run `./scripts/build-app.sh --universal` for a build that supports both Apple silicon and Intel. Upstream installers follow the original project. Build from this repository to get the changes above.

## Menu bar and settings

Click the cat icon in the menu bar to open the panel. The app starts in Simplified Chinese. Click the globe button at the top to switch to English. The preview shows the muted panel alongside **Mechanism & Sprites**.

<div align="center">
  <img src="docs/media/app-ui.png" alt="Muted settings at 75% size and 70% opacity beside the frame controls for the Walk animation" width="100%" />
</div>

- **Position** — Pick **On cursor**, **Companion** or **Corner**. In the first two modes you can choose **Off**, **Dot** or **Laser** for the pointer target.
- **Sound and animation** — With sound enabled, control click, scroll, meow, shake and sleep sounds individually. Even while muted, **Volume meow** can display a `MEOW!` bubble. Turn off the corresponding reaction to hide it.
- **Pause and resume** — Use the top-right button or `⌘⌥P`. To launch straight into settings, run `open build/CatCursor.app --args --settings`.
- **Accessibility** — Typing avoidance and interactions such as clicks in other apps use Accessibility access. The panel links to **System Settings → Privacy & Security → Accessibility**. Pointer tracking, shake gestures and idle naps work without granting access.

## Desktop reactions

<div align="center">
  <img src="docs/media/interactions.gif" alt="Paw swats, purring hearts, rolling, a volume-triggered meow and a wake-up stretch" width="840" />
</div>

| Input | Cat behavior |
| --- | --- |
| Move the pointer | Walks or runs to match your speed and leans into turns. |
| Left, right or middle click | Swats with the left, right or both paws. If the target is far away, the cat dashes over first. |
| Drag or scroll | Hangs onto the pointer during a drag, or curls into a ball, rolls and bounces upright. |
| Rub, tease or shake | Purrs and turns, watches and pounces, or spins and falls over. |
| Adjust system volume | Turns and meows with a hand-drawn speech bubble. |
| Type in a text field | With **Avoid typing** enabled, moves away from the detected input area. |
| Leave the pointer still | Sits, gets drowsy, lies down and sleeps. Stretches when waking up. |

### Coats and appearance

<div align="center">
  <img src="docs/media/coats-showcase.gif" alt="Black, Orange, Tuxedo, Snow and Tabby side by side" width="840" />
</div>

Choose a size from 60% to 160%. Each coat has a distinct voice pitch. The app uses `AVAudioEngine` to play 14 bundled cat sounds.

### 17 animations and the inspector

<div align="center">
  <img src="docs/media/all-clips-gallery.gif" alt="All 17 procedural animations including idle, run, paw swats, roll and sleep" width="840" />
</div>

Open **Mechanism & Sprites** to rotate the cat, reveal its skeleton and play clips at 0.25x, 0.5x or full speed. Click a frame in **Sprite sheet** to inspect that pose. **Playground** lets you bat a ball of yarn and try a simulated volume slider.

## Rendering and performance

<div align="center">
  <img src="docs/media/mechanism-rig.gif" alt="A rotating cat silhouette next to the matching color-coded 3D skeleton" width="840" />
</div>

`CatCursorCore` solves a 3D pose using two-bone inverse kinematics for each leg and a 12-segment tail. A camera tilted down 22° projects the body into nine signed distance fields. Marching Squares traces the contours for the white sticker outline. Metal and Core Graphics share the pose data, and the app chooses a renderer for each frame. Small movements shift the cat's layer within the overlay, reducing window repositioning.

The simulation targets 60 Hz even when the app draws fewer frames.

**Performance sample on an Apple M5**

During development, a Release build averaged **8.8% process CPU** at about **60 redraws per second** over three runs. Each run used two seconds of warm-up and eight seconds of sampling with Black at 75% size, 70% opacity, the target dot off and sound muted. A simulated pointer path replaced live input monitoring. Hardware, display scaling, coat and animation all affect results.

## Development and verification

```bash
swift test
swift test -c release
```

Tests cover the state machine, rig, frame scheduling, Metal output against a reference image and menu bar panel sizing. The GPU comparison requires unified memory and 4x multisampling.

After a native build, use these commands to check the audio assets, export the app icon and render a visual test sheet.

```bash
.build/release/CatCursor --verify-audio
.build/release/CatCursor --export-icon icon.png 1024
.build/release/CatCursor --render-qa-sheet qa-sheet.png
```

| Area | Source |
| --- | --- |
| Behavior and frame scheduling | [CatStateMachine.swift](Sources/CatCursorCore/Core/CatStateMachine.swift) · [RenderCadence.swift](Sources/CatCursorCore/Core/RenderCadence.swift) |
| GPU and fallback rendering | [MetalCat.swift](Sources/CatCursorCore/Rendering/MetalCat.swift) · [CatRenderer.swift](Sources/CatCursorCore/Rendering/CatRenderer.swift) |
| App lifecycle and desktop overlay | [AppDelegate.swift](Sources/CatCursor/App/AppDelegate.swift) · [CatOverlayWindow.swift](Sources/CatCursor/UI/CatOverlayWindow.swift) |
| Menu bar and preferences | [MenuBarPopoverView.swift](Sources/CatCursor/UI/MenuBarPopoverView.swift) · [AppSettings.swift](Sources/CatCursorCore/App/AppSettings.swift) |

## Contributing and license

Report bugs in [Issues](https://github.com/bearea/cat-cursor/issues), share ideas in [Discussions](https://github.com/bearea/cat-cursor/discussions) or open a [pull request](https://github.com/bearea/cat-cursor/pulls) against `main` in `bearea/cat-cursor`. For performance reports, include your Mac's chip, macOS version, coat, size and the action that triggers the issue.

Thanks to [wxwxOk](https://github.com/wxwxOk/cat-cursor) for the native macOS project, inspired by the [Cat cursor web demo](https://play.catcursor.space/). This fork and its changes are available under the [MIT license](LICENSE).

Community · [LINUX DO](https://linux.do)
