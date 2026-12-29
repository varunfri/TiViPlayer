## What's New in TiViPlayer TV v1.1.13

### Cross-Platform Media History & Resume Data
- **SQLite `media_history` Table**: Persists recently played streams (Live & VOD), play counts, playlist/group metadata, last-played timestamps, and VOD resume positions across Android, Android TV, macOS, Desktop, and iOS.
- **Immediate Position Flush**: Saves VOD progress immediately when pausing, switching channels, entering PiP, or moving the app to the background.
- **Settings Controls (`MEDIA HISTORY & PRIVACY`)**: Added a **Store Media History & Resume Data** toggle, a **Recently Played** viewer dialog (with progress bars and per-item remove), and a **Clear Media History** action.

### Smooth YouTube-Style PiP (All Platforms)
- **Android System PiP**: Added `sourceRectHint` tracking from `VideoPlayerWidget`, enabled `setSeamlessResizeEnabled(true)` (Android 12+), prevented double transitions in `onUserLeaveHint()` on Android 12+, and removed the **Next Channel** button so outside-app PiP shows only Play/Pause.
- **Desktop Floating PiP**: Removed the **Next Channel** button for minimal, consistent outside-app controls.
- **In-App Floating PiP (`SmoothPipOverlay`)**: Upgraded floating mini-player across mobile, desktop, and web with spring entrance animation, momentum-based 4-corner snapping, swipe-sideways-to-dismiss, pinch-to-resize, and auto-hiding controls.

### Beta Update Fixes
- **Android/macOS `versionCode` Comparison**: Decoded CI-encoded `versionCode` values (`BASE_NUM * 100 + suffix` and legacy `BASE_NUM`) back to logical `+suffix` numbers in `AppUpdateService` so `+N` beta updates compare accurately and display cleanly.
- **Settings & Startup Checks**: Updated manual and startup update checks to honor `betaUpdatesEnabled` (`hasUpdateFor`) and clear stale beta updates when toggling the setting off.
- **CI `versionCode` Scaling**: Fixed `release.yml` so non-beta releases scale `BASE_NUM * 100` (e.g. `1.1.13` → `1011300`) and never look older than prior `+N` builds.

### Android Dolby Atmos & Surround Audio
- **Capability Detection & Output Mode**: Added native Android detection for Dolby Atmos (`E-AC-3 JOC`), `AC-3`, `E-AC-3`, `DTS`, `TrueHD`, native decoders, and `Spatializer`, plus a persisted **Audio Output** setting (`Auto`, `Passthrough`, `Stereo PCM`).
- **ExoPlayer Audio Init Order**: Applied `AudioAttributes` (`USAGE_MEDIA`, `CONTENT_TYPE_MOVIE`, `SPATIALIZATION_BEHAVIOR_AUTO`) before `prepare()` so Media3 negotiates direct/passthrough profiles and Spatializer from startup.
