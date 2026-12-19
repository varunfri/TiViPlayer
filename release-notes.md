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
- **Android TV Adaptive UI & Movable PiP**: Detects Android TV (`android.software.leanback`) via `device_info_plus` to keep landscape 10-foot 3-column TV layout, adds movable drag-and-snap in-app PiP on desktop and mobile, and updates desktop shortcuts (`Cmd/Win+F` fullscreen, `Cmd/Win+S` search).
