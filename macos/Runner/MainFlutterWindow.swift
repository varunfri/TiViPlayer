import Cocoa
import FlutterMacOS
import MediaPlayer

class MainFlutterWindow: NSWindow {
  private var mediaChannel: FlutterMethodChannel?
  private var commandsRegistered = false

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    setupMediaControlsChannel(controller: flutterViewController)

    super.awakeFromNib()
  }

  private func setupMediaControlsChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "com.app.tvplayer/media_controls",
      binaryMessenger: controller.engine.binaryMessenger
    )
    self.mediaChannel = channel

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "updateNowPlaying" {
        let args = call.arguments as? [String: Any]
        let active = args?["active"] as? Bool ?? false
        let title = args?["title"] as? String ?? ""
        let subtitle = args?["subtitle"] as? String ?? ""
        let isPlaying = args?["isPlaying"] as? Bool ?? false
        self.updateNowPlaying(
          active: active,
          title: title,
          subtitle: subtitle,
          isPlaying: isPlaying
        )
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func ensureRemoteCommandsRegistered() {
    guard !commandsRegistered else { return }
    commandsRegistered = true

    let center = MPRemoteCommandCenter.shared()
    center.playCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "play")
      return .success
    }
    center.pauseCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "pause")
      return .success
    }
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "togglePlayPause")
      return .success
    }
    center.stopCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "stop")
      return .success
    }
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "next")
      return .success
    }
    center.previousTrackCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "previous")
      return .success
    }
    center.skipForwardCommand.preferredIntervals = [10]
    center.skipForwardCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "seekForward")
      return .success
    }
    center.skipBackwardCommand.preferredIntervals = [10]
    center.skipBackwardCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("onMediaCommand", arguments: "seekBackward")
      return .success
    }
  }

  private func setRemoteCommandsEnabled(_ enabled: Bool) {
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.isEnabled = enabled
    center.pauseCommand.isEnabled = enabled
    center.togglePlayPauseCommand.isEnabled = enabled
    center.stopCommand.isEnabled = enabled
    center.nextTrackCommand.isEnabled = enabled
    center.previousTrackCommand.isEnabled = enabled
    center.skipForwardCommand.isEnabled = enabled
    center.skipBackwardCommand.isEnabled = enabled
  }

  private func updateNowPlaying(
    active: Bool,
    title: String,
    subtitle: String,
    isPlaying: Bool
  ) {
    let infoCenter = MPNowPlayingInfoCenter.default()
    if !active {
      setRemoteCommandsEnabled(false)
      infoCenter.nowPlayingInfo = nil
      infoCenter.playbackState = .stopped
      return
    }

    ensureRemoteCommandsRegistered()
    setRemoteCommandsEnabled(true)

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title.isEmpty ? "TiViPlayer" : title,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
    ]
    if !subtitle.isEmpty {
      info[MPMediaItemPropertyArtist] = subtitle
    }
    infoCenter.nowPlayingInfo = info
    infoCenter.playbackState = isPlaying ? .playing : .paused
  }
}
