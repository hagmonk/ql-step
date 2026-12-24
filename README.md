# ql-step

> [!WARNING]
> <img width="100" alt="image" src="https://github.com/user-attachments/assets/665fbe7a-7a20-48b0-af6d-e2f6a3a114d8" />
>
> **This project is the work of robots and should be considered disposable software.**

*Quick Look & Finder thumbnail support for STEP (`.step` / `.stp`) CAD files on macOS, rendered with OpenCascade and SceneKit (Metal).*

<img width="922" height="755" alt="Screenshot 2026-08-07 at 8 14 34 PM" src="https://github.com/user-attachments/assets/3e49846c-204a-4fe0-9432-fa7c687f8ecc" />

**ql-step** supports exploded assembly views and detects object coloring.

<img width="922" height="755" alt="Screenshot 2026-08-07 at 8 14 56 PM" src="https://github.com/user-attachments/assets/b203433c-67c8-4182-b8f6-cdbe4356565d" />


## Installing

```sh
brew install --cask hagmonk/tap/ql-step
```

The cask installs the app. Open it once after installing, and again after each
`brew upgrade`, so macOS registers both Quick Look extensions:

```sh
open -g /Applications/QuickLookStep.app
```

I even paid for a Developer ID to distribute this!

Alternatively, download `QuickLookStep-<version>.zip` from
[Releases](https://github.com/hagmonk/ql-step/releases), unzip, move
`QuickLookStep.app` to `/Applications`, and open it once to register the
extensions. If previews don't appear, see
[Troubleshooting](#troubleshooting).

Requires macOS 15 (Sequoia) or newer on Apple Silicon.

## Architecture

**ql-step** leans on OpenCascade to understand STEP files, which is what allows
it to pick up on assemblies. Performance could be improved for very complex 
assemblies but for the majority of STEP files it should be near-instantaneous.

```
.step bytes/file ──► StepPreviewKit.framework ──► Quick Look adapters / host app
                     occt-bridge (OpenCascade)    interactive preview / thumbnail
                     SceneKit/Metal renderer
```

### Reuse in a Swift app

I built an app for personal use that leans on `StepPrefixKit` in this repo, allowing
me to present a huge tiled grid of STEPs, each of which can be interacted with and
rotated. This isn't publicly available but it should be trivial to have your Claudex of
choice code you up something similar.

<img width="1459" height="1109" alt="Screenshot 2026-08-10 at 3 28 41 PM" src="https://github.com/user-attachments/assets/195d82e4-104f-4393-8f12-d1b95614362d" />

Below are some LLM generated notes that may be useful.

#### Linking

`StepPreviewKit` is consumed **from source via SwiftPM as a local package**.
Building requires Xcode and `brew install opencascade` (override the prefix
with `OCCT_PREFIX` in the environment).

```sh
git submodule add https://github.com/hagmonk/ql-step   # or plain clone
```

```swift
// Package.swift
dependencies: [
    .package(path: "ql-step"),
],
targets: [
    .target(
        name: "YourApp",
        dependencies: [.product(name: "StepPreviewKit", package: "ql-step")]
    ),
]
```

In an Xcode app project, File → Add Package Dependencies → Add Local instead.

The SwiftPM build links OpenCascade from the Homebrew prefix, so the machine
*running* your app needs it too. To redistribute instead, bundle the
transitive OCCT dylib closure into your app and rewrite install names to
`@rpath` — `occt-bridge/bundle-occt.sh` does exactly this for
QuickLookStep.app and is the reference for doing it in your own build.

#### API

```swift
import StepPreviewKit

let scene = try StepSceneLoader.scene(from: stepData, name: "part.step")
let view = StepPreviewView(scene: scene)
```

For file-backed content, use `StepSceneLoader.scene(fromFileAt:)`. For
off-screen thumbnails, use `StepThumbnailRenderer`.

`StepPreviewView` resets the camera each time a new scene is displayed. If you
embed AppKit directly, prefer `StepPreviewContainerView`; it includes the same
SceneKit view, full-rotation camera rig, double-click reset, mouse/trackpad
input, and conditional Explode slider used by the Quick Look extension and the
host app. Use `StepPreviewView.configuredSceneView()` or
`StepPreviewView.replaceWithConfiguredSceneView(_:)` only when you need the raw
`SCNView` without framework-owned controls.

Exploded view is preview-only. Use the SwiftUI wrapper's `explosionAmount`
parameter, `StepPreviewContainerView.setExplosionAmount(_:)`, or drive a raw
AppKit view/scene directly:

```swift
previewView.setExplosionAmount(0.6)
StepPreviewView.setExplosionAmount(0.6, in: scnView)
StepPreviewView.setExplosionAmount(0, in: scene)
```

For dense grids or canvases where close-up silhouette fidelity matters less
than throughput, use the coarser preset:

```swift
let scene = try StepSceneLoader.scene(
    from: stepData,
    name: "part.step",
    options: .fastPreview
)
```

The default tessellation mirrors f3d's OCCT settings (`0.1` linear / `0.5`
angular deflection). `.fastPreview` uses `0.5` / `1.0`, which cuts the
bundled 178CT fixture from 133,099 triangles to 58,469 triangles.

For high-throughput batch rendering, drive concurrency outside the framework
with a bounded worker pool. On the 16-logical-CPU development machine used for
profiling, `.fastPreview` scene creation on the 178CT fixture scaled from about
1.03 jobs/s at one worker to 2.78 jobs/s at four workers and 3.06 jobs/s at
eight workers; 16 workers dropped to 2.63 jobs/s. `Options` also exposes
`parallelMeshing`; the default remains `true` for single previews, but batch
callers can experiment with `false` if their files spend more time meshing than
STEP-transfer parsing:

```swift
let options = StepSceneLoader.Options(
    linearDeflection: 0.5,
    angularDeflection: 1.0,
    parallelMeshing: false
)
```

### Profiling

```sh
make bench
QLSTEP_PROFILE=1 swift run -c release StepPreviewBench path/to/part.stp 1 0
swift run -c release StepPreviewBench path/to/part.stp 5 1 0.5 1.0
swift run -c release StepPreviewBench parallel path/to/part.stp 8 32 0.5 1.0 scene-data
swift run -c release StepPreviewBench parallel path/to/part.stp 8 32 0.5 1.0 scene-data mesh-serial
```

`QLSTEP_PROFILE=1` prints the OCCT phase breakdown. `QLSTEP_LOG_LOADS=1`
re-enables per-load framework logging; it is off by default so bulk rendering
doesn't pay for `NSLog` on every scene.

## Requirements

* macOS 15 (Sequoia) or newer, Apple Silicon
* Building: Xcode and `brew install opencascade`

## Building & installing

```sh
make install        # builds everything, packages, copies to /Applications
make test           # builds the reusable framework tests
```

which runs:

1. `make occt-bridge` — compiles `libocctbridge.dylib` against Homebrew
   OpenCascade.
2. `xcodebuild` (ad-hoc signed, arm64) — `StepPreviewKit.framework`, app, and
   both extensions.
3. `occt-bridge/bundle-occt.sh` — copies the transitive OCCT dylib closure
   into `Contents/Frameworks`, rewrites Homebrew install names to `@rpath`,
   and re-signs everything inner-out preserving entitlements.
4. `scripts/register-quicklook.sh` — registers and enables both extensions,
   flushes Quick Look caches, and restarts the Quick Look services.

If the extensions still don't activate: `System Settings` → `General` →
`Login Items and Extensions` → enable both under `QuickLookStep`.

## Troubleshooting

**Previews never appeared after installing or upgrading.** Open the app once
(`open -g /Applications/QuickLookStep.app`) with the screen unlocked: macOS
registers the extensions of a downloaded app only after its first launch has
been approved, and a `brew upgrade` replaces the registered copy. If that is
not enough, run the repair script:

```sh
bash /Applications/QuickLookStep.app/Contents/Resources/register-quicklook.sh
```

**Previews stopped after installing another CAD or EDA app.** macOS has no
system type for STEP, so every app that handles STEP declares its own type
identifier for `.step`/`.stp`. When more than one is installed, LaunchServices
picks a single identifier for the extension by a rule Apple does not document,
and Quick Look only offers a file to extensions that list that exact
identifier. A newly installed app can therefore take the extension away.

See which identifier STEP files resolve to now:

```sh
swift -e 'import UniformTypeIdentifiers; print(UTType.types(tag: "step", tagClass: .filenameExtension, conformingTo: nil).map(\.identifier))'
```

The first entry is the one in effect. If it is not in `QLSupportedContentTypes`
in `QuickLookStep/StepPreview/Info.plist` and
`QuickLookStep/StepThumbnail/Info.plist`, add it to both and cut a release.
Identifiers claimed today: `com.hagmonk.step`, `org.kicad.step` (KiCad 11),
`com.bambulab.step` (Bambu Studio), `com.shapr3d.step`, `com.shapr3d.stp`,
`a360.step`, `public.step`.

## License

MIT.
