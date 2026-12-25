## What's New in TiViPlayer TV

### Android TV, D-Pad & Google TV Remote
- **Native Android TV Text Input & Google TV Remote**: Integrated `android_tv_text_field` (`NativeTextField`) inside `TvAdaptiveTextField` so **Google TV Remote** mobile keyboards and Android TV IMEs work reliably while preserving D-Pad Up/Down focus traversal.
- **Refactored TV Player HUD & Back Stack**: Persistent HUD (`AnimatedOpacity` + `IgnorePointer` + `FocusScope`) with 4-second auto-hide, wake-up focus on Play/Pause without accidental toggle, `KeyRepeatEvent` seek-bar scrubbing, inactive `libmpv` disposal on ExoPlayer switches, and clean Back navigation (HUD → Channels → Exit dialog).
- **TV APK Compatibility**: Marked optional hardware features (`wifi`, `faketouch`) as `required="false"`, enabled compressed `jniLibs.useLegacyPackaging`, and aligned `run.sh` `--build-number` with `pubspec.yaml`.

### Xtream & Stalker VOD + Content Filtering
- **Live TV, Movies & Series Separation**: Added **All**, **Live TV**, **Movies**, and **Series** filter chips across Desktop, Mobile, and Android TV to separate categories and streams cleanly.
- **Xtream & Stalker VOD Support**: Hardened `XtreamService` (`fetchAllStreams`) with browser headers, `List`/`Map` JSON normalization, 60s VOD timeout, and Stalker Portal `type=vod` fetching.
- **Accurate Live TV Classification**: Fixed `PlaybackClassifier` so Xtream Live TV streams (`/live/` / `.ts`) in categories named `"Movies"` are never misclassified as VOD.

### UI, Playback & Mobile Fixes
- **Redesigned EPG Guide**: Added 5-day date selector pills, `"channels with EPG"` / `"Updated ... ago"` status row, 24-hour synchronized timeline, and a continuous vertical purple "Now" indicator line.
- **Minimal Player HUD & Clean Error View**: Moved the player title to the top (without logo), introduced a sleek single-row bottom control bar, hid progress indicators on live streams, and simplified the stream error overlay.
- **Resizable Desktop Split View**: Added a draggable vertical resize handle between the Channels Grid/List and the EPG Detail Panel (double-tap to reset).
- **No Startup Autoplay & Desktop Play Fix**: Disabled autoplay on app open and ensured Desktop Play/Fullscreen starts or resumes the selected channel.
- **Mobile Navigation & Layout Fixes**: Fixed mobile grid/list scroll-up on tap, prevented Desktop UI from showing in mobile landscape browse mode, fixed Mobile Back-button exit confirmation, and streamlined the bottom bar (DVR remains in Settings).
