# Photo Animator & Cinemagraph: Lumotion

A native SwiftUI app for iPhone and iPad (iOS 16 or later) that turns a photo into a looping animation and a short video into a cinemagraph, then exports an MP4, a GIF or a still image. Everything is processed on the device. Bundle id `com.ecomswift.lumotion`.

Free, with no account and no in-app purchases. The only ad is a Google AdMob banner at the end of the Home screen.

## Build

The project compiles only on macOS with Xcode 26 or later.

```sh
brew install xcodegen
xcodegen generate
open Lumotion.xcodeproj
```

CI (`.github/workflows/ios.yml`) runs the unit tests, checks the Release build, takes screenshots and runs the UI tests on iPhone and iPad.

## Layout

| Path | What is in it |
|---|---|
| `Sources/Engine` | rendering, effects, export |
| `Sources/Features` | Home, editor, export and Settings screens |
| `Sources/Ads` | consent, tracking prompt, banner, Report an ad |
| `Config` | AdMob ids: test ids for Debug, production ids for Release |
| `docs/store`, `docs/legal` | store listing, review notes, privacy policy and terms |
| `website` | the static site (`python website/build_site.py`) |

Store copy is edited in `docs/store/listing/*.txt`; `python tools/build_store_metadata.py` checks the limits and writes `docs/store/metadata.md`.
