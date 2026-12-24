## What's New in TiViPlayer TV

### Mobile UI & VLC-Style Player
- **Playlists Tab & Full-Screen Pages**: Browse playlists in a dedicated **Playlists** tab before **Channels**, view items in **Grid or List** mode, and launch directly into fullscreen playback. **Guide**, **Favorites**, and **DVR** now render full-screen.
- **Playlist Manager Bottom Sheet**: Add and manage M3U URLs, local files, and Xtream sources from a modern modal bottom sheet with keyboard-aware padding.
- **Redesigned DVR Page**: Clean pill-based filter tabs (**All**, **Active**, **Completed**, **Scheduled**) with live count badges and a streamlined header and empty state.
- **VLC-Style Touch Player**: Auto-hiding controls, screen lock, double-tap fullscreen toggle, fullscreen landscape sensor rotation, tap-to-close controls, and swipe gestures for screen brightness and **device media volume**.
- **Transparent Compact Stream Settings**: Frosted-glass 2-column sidebar layout for **Video Quality**, **Aspect Ratio**, **Audio Tracks**, **Subtitles**, and **Buffer & Speed**.

### Smart Engine, Persistence & Parental Control
- **Auto Engine Routing**: Automatically routes DRM/DASH (`.mpd`, Widevine, ClearKey) streams to **ExoPlayer** and HLS/TS/VOD streams to **`libmpv`**.
- **VOD Timestamp Resume**: Automatically saves and resumes VOD playback from your last watched timestamp.
- **Persistent Logo Caching**: Caches channel and playlist logos in memory and on disk so logos load instantly without repeated network requests.
- **Parental Control**: Lock playlists with device biometrics (`local_auth`) or a 4-digit PIN.
- **YouTube-Style PiP & Borderless Desktop PiP**: In-app floating mini-player + optional Background PiP (over other apps) in Settings, and automatic title-bar hiding in Desktop PiP mode.
- **In-App Updates & Beta Channel**: Download and install APK/DMG releases directly inside the app with formatted Markdown release notes, cached installer reuse on install retry/permission prompt, and an **Enable Beta Updates** toggle in Settings.
- **Android TV 10-Foot UI & Movable PiP**: Dedicated minimal Android TV home screen (left navigation rail, category chips, channel card grid, Now Playing panel, D-Pad Up/Down channel preview + OK-to-switch, bottom-center flat toasts, Exit confirmation dialog), plus movable drag-and-snap in-app PiP on desktop and mobile.

### Keyboard Shortcuts, Parental Lock & Reliability Fixes
- **Updated Desktop Shortcuts**: `F`, `Cmd+F`, `Win+F`, `Ctrl+F`, and `F11` now toggle **App Window Fullscreen** on desktop (automatically exiting Desktop PiP if active), while `T` toggles **Video / Theater Fullscreen** and `/` or `Cmd/Win+S` opens search.
- **Locked Playlist Protection in EPG Guide**: Fixed a critical privacy bug where locked playlists could appear in the EPG Guide. Locked playlists are now hidden across the **EPG Grid**, **EPG Detail Panel**, category bars, and bottom channel list, with EPG queries and playback blocked until unlocked via biometrics or PIN.
- **Scoped TLS Certificate Validation**: Replaced global self-signed certificate bypass with scoped validation that allows self-signed certificates only for private/LAN and configured IPTV/EPG hosts while enforcing strict TLS verification on GitHub updates and public HTTPS endpoints.
- **Playlist, DRM & EPG Data Integrity**: Preserves DRM keys/schemes and Live/VOD metadata when saving or refreshing playlists, prevents deleting one playlist from wiping EPG data shared by remaining playlists, and guards local or demo playlists during refresh.
- **Cleaner Playback Architecture & Test Suite**: Extracted dedicated playback classification and Android ExoPlayer/`libmpv` routing logic with expanded unit and widget test coverage for core reliability, keyboard shortcuts, and parental lock enforcement.
