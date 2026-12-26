## What's New in TiViPlayer TV

### Android Media3 & Codec Playback Improvements
- **Jetpack Media3 `1.11.2` + FFmpeg Audio Decoder**: Upgraded `video_player_android` to unified `androidx.media3` `1.11.2` with `media3-ffmpeg-decoder` (`1.9.0+1`) and `DefaultRenderersFactory` (`EXTENSION_RENDERER_MODE_ON` + decoder fallback) for `E-AC-3` / `AC-3` / `DTS` audio support.
- **Automatic Software Decoding Fallback (`libmpv` / `dav1d`)**: Added automatic fallback from ExoPlayer/Media3 or `libmpv` hardware decoding to `libmpv` software decoding (`hwdec=no`, multi-threaded `dav1d`, stereo downmix) on Android when a device lacks hardware support for codecs like **10-bit AV1 (`p010`)** or **5.1 E-AC-3**.
- **Fixed `/mpd/` Fallback on Direct Streams**: Disabled erroneous `/mpd/<id>?q=auto&pm=hd` and `/play/<id>` WebView fallbacks for `/teleplay/stream/`, `/movie/`, `/series/`, `/vod/`, and direct media URLs so playback errors are handled accurately instead of triggering `404` requests.

### Playlist Date Parsing & Sorting
- **M3U / Xtream / Stalker Date Extraction**: Parsed `added`, `release-date`, `publish-date`, `tvg-date`, `date`, `tvg-year`, `year`, and title date tags into `Channel.addedDate` with SQLite `added_date` persistence.
- **New Channel Sort Options**: Added **Newest First**, **Oldest First**, and **Custom Date** (date picker) to the channel sort menu.
