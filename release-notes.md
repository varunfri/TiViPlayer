## What's New in TiViPlayer TV v1.1.13+1 (Beta)

### Route-Aware Enhanced Audio Output Delivery
- **Live Android Route Detection**: Tracks active output route (`HDMI / eARC`, `Bluetooth`, `Wired / USB`, `Speaker`) via `AudioDeviceCallback` and `Spatializer.OnSpatializerStateChangedListener`, using `getAudioDevicesForAttributes` on API 33+ and `Spatializer.canBeSpatialized` on API 32+.
- **Route-Safe Passthrough & Multichannel Guards**: Scopes Dolby Atmos (`E-AC-3 JOC`) / surround encoding checks strictly to HDMI routes, blocks raw `audio-spdif` on speakers, wired headphones, and Bluetooth (even if Passthrough is forced), and downmixes non-spatial speakers cleanly to stereo.
- **Cross-Platform Audio Enhancement Presets**: Added persisted **Audio Enhancement** settings (`Original`, `Dialogue Boost`, `Night Mode`, `Rich / Spatial`) under **PLAYBACK & ENGINE** using live `libmpv` `af` filters (auto-bypassed during passthrough; `Rich / Spatial` auto-bypasses when native Atmos/Spatial Audio is active).
- **Live Route Updates**: Applies route/enhancement changes immediately with zero stream reload and displays a brief toast when Android output routes change.

### Full-Screen VLC-Style Touch Gestures
- **Decoupled `PlayerGestureController`**: Strict axis-locking state machine (`idle`, `seeking`, `adjustingVolume`, `adjustingBrightness`, `pinching`) with `28dp` edge dead zones to avoid hijacking Android back/notification gestures.
- **Variable-Distance Horizontal Swipe Seeking**: Dynamic VLC-style seek window (`1:1` up to `60s`, `15%` clamped to `60s–180s` for longer streams) with a non-linear curve, mid-drag direction reversal, live `[Target] ([+/-Delta])` pill, and single `seekTo()` commit on release (disabled cleanly on live streams).
- **Split-Screen Brightness & Volume**: Left-half vertical drag adjusts local Android window brightness (`window.attributes.screenBrightness`, automatically restored on fullscreen exit/dispose); right-half adjusts media volume. Indicators render on the opposite side of the thumb.
- **Stacked Double-Tap & Two-Finger Pinch**: Consecutive left/right double-taps within `600ms` stack `±10s` jumps with animated arc ripples; center double-tap toggles Play/Pause; two-finger pinch toggles `Cover` (`Zoom: Fill`) / `Contain` (`Zoom: Fit`) while canceling single-finger drags.
- **Active Gestures While Locked**: Touch gestures remain usable when controls are locked while buttons/bars stay hidden (tap to reveal **Unlock**).
