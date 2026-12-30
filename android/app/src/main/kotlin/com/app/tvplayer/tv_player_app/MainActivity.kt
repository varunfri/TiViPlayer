package com.app.tvplayer.tv_player_app

import android.app.AppOpsManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.MediaCodecList
import android.media.Spatializer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Rational
import android.view.WindowManager
import androidx.core.content.FileProvider
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import java.io.File
import java.io.FileInputStream
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private val channelName = "com.app.tvplayer/pip"
    private val mediaSessionChannelName = "com.app.tvplayer/media_session"
    private var pipChannel: MethodChannel? = null
    private var mediaSessionChannel: MethodChannel? = null
    private var mediaControllerFuture: ListenableFuture<MediaController>? = null
    private var autoEnterPip: Boolean = false
    private var currentNumerator: Int = 16
    private var currentDenominator: Int = 9
    private var currentIsPlaying: Boolean = true
    private var currentSourceRect: Rect? = null
    private var audioManager: AudioManager? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private val audioFocusChangeListener = AudioManager.OnAudioFocusChangeListener {
        // Focus changes are handled gracefully by the system / player engines.
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var audioCallbacksRegistered = false
    private var audioDeviceCallback: AudioDeviceCallback? = null
    private var spatializerListener: Any? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
        audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    }

    companion object {
        const val ACTION_PIP_PLAY_PAUSE = "com.app.tvplayer.ACTION_PIP_PLAY_PAUSE"
        const val ACTION_PIP_NEXT_CHANNEL = "com.app.tvplayer.ACTION_PIP_NEXT_CHANNEL"
        const val ACTION_PIP_REWIND_5 = "com.app.tvplayer.ACTION_PIP_REWIND_5"
        const val ACTION_PIP_FORWARD_5 = "com.app.tvplayer.ACTION_PIP_FORWARD_5"
        const val ACTION_PACKAGE_INSTALL_RESULT = "com.app.tvplayer.ACTION_PACKAGE_INSTALL_RESULT"
    }

    private var installReceiverRegistered = false
    private var pendingInstallResult: MethodChannel.Result? = null

    private val packageInstallReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val status = intent?.getIntExtra(
                PackageInstaller.EXTRA_STATUS,
                PackageInstaller.STATUS_FAILURE
            ) ?: return
            if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                val confirmIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                if (confirmIntent != null) {
                    confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    try {
                        startActivity(confirmIntent)
                        pendingInstallResult?.success("STARTED")
                        pendingInstallResult = null
                        return
                    } catch (e: Exception) {
                        pendingInstallResult?.error("INSTALL_FAILED", e.message, null)
                        pendingInstallResult = null
                        return
                    }
                }
            } else if (status == PackageInstaller.STATUS_SUCCESS) {
                pendingInstallResult?.success("STARTED")
                pendingInstallResult = null
            } else {
                val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                    ?: "PackageInstaller failed (status=$status)"
                pendingInstallResult?.error("INSTALL_FAILED", msg, null)
                pendingInstallResult = null
            }
        }
    }

    private var playPausePendingIntent: PendingIntent? = null
    private var nextPendingIntent: PendingIntent? = null
    private var rewind5PendingIntent: PendingIntent? = null
    private var forward5PendingIntent: PendingIntent? = null

    private val pipActionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                ACTION_PIP_REWIND_5 -> {
                    pipChannel?.invokeMethod("rewind5", null)
                }
                ACTION_PIP_PLAY_PAUSE -> {
                    currentIsPlaying = !currentIsPlaying
                    updatePipParamsAndActions(currentIsPlaying)
                    pipChannel?.invokeMethod("togglePlayPause", null)
                }
                ACTION_PIP_FORWARD_5 -> {
                    pipChannel?.invokeMethod("forward5", null)
                }
                ACTION_PIP_NEXT_CHANNEL -> {
                    pipChannel?.invokeMethod("nextChannel", null)
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pipChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        mediaSessionChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            mediaSessionChannelName
        )
        setupMediaSessionChannel()

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.app.tvplayer/updater")
            .setMethodCallHandler { call, result ->
                if (call.method == "installApk") {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "Missing APK path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            val openedSettings = openUnknownSourcesSettings()
                            if (openedSettings) {
                                result.success("PERMISSION_REQUIRED")
                                return@setMethodCallHandler
                            }
                        }

                        val file = File(path)
                        if (!file.exists()) {
                            result.error("INVALID_PATH", "APK file not found", null)
                            return@setMethodCallHandler
                        }

                        val isTv = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
                        if (isTv) {
                            installWithPackageInstaller(file, result)
                            return@setMethodCallHandler
                        }

                        val apkUri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            file
                        )

                        val installPackageIntent = Intent(Intent.ACTION_INSTALL_PACKAGE).apply {
                            setDataAndType(apkUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)
                        }
                        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(apkUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }

                        val launched = tryStartInstallIntent(installPackageIntent) ||
                            tryStartInstallIntent(viewIntent)

                        if (!launched) {
                            installWithPackageInstaller(file, result)
                        } else {
                            result.success("STARTED")
                        }
                    } catch (e: Exception) {
                        result.error("INSTALL_FAILED", e.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }

        setupPendingIntents()
        registerPipReceiver()
        registerAudioRouteCallbacks()

        pipChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "isPipSupported" -> {
                    val supported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                    result.success(supported)
                }
                "isPipAllowed" -> {
                    result.success(isPipAllowed())
                }
                "openPipSettings" -> {
                    result.success(openPipSettings())
                }
                "isInPipMode" -> {
                    val inPip = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        isInPictureInPictureMode
                    } else {
                        false
                    }
                    result.success(inPip)
                }
                "enterPip" -> {
                    val num = call.argument<Int>("numerator") ?: 16
                    val den = call.argument<Int>("denominator") ?: 9
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: true
                    val rect = parseSourceRect(call.argument<Map<String, Any>>("sourceRect"))
                    currentNumerator = num
                    currentDenominator = den
                    currentIsPlaying = isPlaying
                    if (rect != null) currentSourceRect = rect
                    val entered = enterPipMode(num, den, isPlaying, currentSourceRect)
                    result.success(entered)
                }
                "setAutoEnterPip" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val num = call.argument<Int>("numerator") ?: 16
                    val den = call.argument<Int>("denominator") ?: 9
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: true
                    val rect = parseSourceRect(call.argument<Map<String, Any>>("sourceRect"))
                    autoEnterPip = enabled
                    currentNumerator = num
                    currentDenominator = den
                    currentIsPlaying = isPlaying
                    if (rect != null) currentSourceRect = rect
                    updatePipParamsAndActions(isPlaying)
                    result.success(true)
                }
                "updatePlaybackState" -> {
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: true
                    currentIsPlaying = isPlaying
                    updatePipParamsAndActions(isPlaying)
                    updateKeepScreenOn(isPlaying)
                    result.success(true)
                }
                "setKeepScreenOn" -> {
                    val keepOn = call.argument<Boolean>("keepOn") ?: false
                    updateKeepScreenOn(keepOn)
                    result.success(true)
                }
                "getWindowBrightness" -> {
                    result.success(getWindowBrightness())
                }
                "setWindowBrightness" -> {
                    val brightness = call.argument<Double>("brightness") ?: -1.0
                    setWindowBrightness(brightness.toFloat())
                    result.success(true)
                }
                "requestAudioFocus" -> {
                    result.success(requestMediaAudioFocus())
                }
                "abandonAudioFocus" -> {
                    abandonMediaAudioFocus()
                    result.success(true)
                }
                "getAudioCapabilities" -> {
                    result.success(getAudioCapabilities())
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun updateKeepScreenOn(keepOn: Boolean) {
        runOnUiThread {
            try {
                if (keepOn) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
    }

    private fun getWindowBrightness(): Double {
        return try {
            val override = window.attributes.screenBrightness
            if (override >= 0f) {
                override.toDouble().coerceIn(0.01, 1.0)
            } else {
                val sys = Settings.System.getInt(
                    contentResolver,
                    Settings.System.SCREEN_BRIGHTNESS,
                    180
                )
                (sys / 255.0).coerceIn(0.01, 1.0)
            }
        } catch (_: Exception) {
            0.7
        }
    }

    private fun setWindowBrightness(brightness: Float) {
        runOnUiThread {
            try {
                val lp = window.attributes
                lp.screenBrightness = if (brightness < 0f) {
                    WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                } else {
                    brightness.coerceIn(0.01f, 1.0f)
                }
                window.attributes = lp
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
    }

    private fun setupPendingIntents() {
        val playPauseIntent = Intent(ACTION_PIP_PLAY_PAUSE).setPackage(packageName)
        playPausePendingIntent = PendingIntent.getBroadcast(
            this,
            101,
            playPauseIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val nextIntent = Intent(ACTION_PIP_NEXT_CHANNEL).setPackage(packageName)
        nextPendingIntent = PendingIntent.getBroadcast(
            this,
            102,
            nextIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val rewind5Intent = Intent(ACTION_PIP_REWIND_5).setPackage(packageName)
        rewind5PendingIntent = PendingIntent.getBroadcast(
            this,
            103,
            rewind5Intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val forward5Intent = Intent(ACTION_PIP_FORWARD_5).setPackage(packageName)
        forward5PendingIntent = PendingIntent.getBroadcast(
            this,
            104,
            forward5Intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun registerPipReceiver() {
        val filter = IntentFilter().apply {
            addAction(ACTION_PIP_REWIND_5)
            addAction(ACTION_PIP_PLAY_PAUSE)
            addAction(ACTION_PIP_FORWARD_5)
            addAction(ACTION_PIP_NEXT_CHANNEL)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(pipActionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(pipActionReceiver, filter)
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private fun isPipAllowed(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val appOps = getSystemService(Context.APP_OPS_SERVICE) as? AppOpsManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appOps?.unsafeCheckOpNoThrow(
                    AppOpsManager.OPSTR_PICTURE_IN_PICTURE,
                    android.os.Process.myUid(),
                    packageName
                )
            } else {
                @Suppress("DEPRECATION")
                appOps?.checkOpNoThrow(
                    AppOpsManager.OPSTR_PICTURE_IN_PICTURE,
                    android.os.Process.myUid(),
                    packageName
                )
            }
            return mode == AppOpsManager.MODE_ALLOWED || mode == AppOpsManager.MODE_DEFAULT
        }
        return false
    }

    private fun openPipSettings(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            return try {
                val intent = Intent(
                    "android.settings.PICTURE_IN_PICTURE_SETTINGS",
                    Uri.parse("package:$packageName")
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                true
            } catch (_: Exception) {
                try {
                    val intent = Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:$packageName")
                    ).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(intent)
                    true
                } catch (_: Exception) {
                    false
                }
            }
        }
        return false
    }

    private fun getSafeRational(numerator: Int, denominator: Int): Rational {
        val num = if (numerator <= 0) 16 else numerator
        val den = if (denominator <= 0) 9 else denominator
        val ratio = num.toFloat() / den.toFloat()
        // Android enforces aspect ratio between 1:2.39 (0.4184) and 2.39:1 (2.3900)
        return when {
            ratio < 0.42f -> Rational(42, 100)
            ratio > 2.38f -> Rational(238, 100)
            else -> Rational(num, den)
        }
    }

    private fun parseSourceRect(map: Map<String, Any>?): Rect? {
        if (map == null) return null
        val left = (map["left"] as? Number)?.toInt() ?: return null
        val top = (map["top"] as? Number)?.toInt() ?: return null
        val right = (map["right"] as? Number)?.toInt() ?: return null
        val bottom = (map["bottom"] as? Number)?.toInt() ?: return null
        if (right <= left || bottom <= top) return null
        return Rect(left, top, right, bottom)
    }

    private fun getPipActions(isPlaying: Boolean): List<RemoteAction> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return emptyList()

        val actions = mutableListOf<RemoteAction>()
        try {
            if (rewind5PendingIntent != null) {
                val rewindIcon = Icon.createWithResource(
                    this,
                    android.R.drawable.ic_media_rew
                )
                actions.add(
                    RemoteAction(
                        rewindIcon,
                        "Rewind 5s",
                        "Rewind 5 seconds",
                        rewind5PendingIntent!!
                    )
                )
            }
            if (playPausePendingIntent != null) {
                val playPauseIcon = Icon.createWithResource(
                    this,
                    if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
                )
                val playPauseAction = RemoteAction(
                    playPauseIcon,
                    if (isPlaying) "Pause" else "Play",
                    if (isPlaying) "Pause" else "Play",
                    playPausePendingIntent!!
                )
                actions.add(playPauseAction)
            }
            if (forward5PendingIntent != null) {
                val forwardIcon = Icon.createWithResource(
                    this,
                    android.R.drawable.ic_media_ff
                )
                actions.add(
                    RemoteAction(
                        forwardIcon,
                        "Forward 5s",
                        "Forward 5 seconds",
                        forward5PendingIntent!!
                    )
                )
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return actions
    }

    private fun buildPipParams(
        numerator: Int,
        denominator: Int,
        isPlaying: Boolean,
        sourceRect: Rect?
    ): PictureInPictureParams {
        val rational = getSafeRational(numerator, denominator)
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(rational)
            .setActions(getPipActions(isPlaying))
        if (sourceRect != null && !sourceRect.isEmpty) {
            builder.setSourceRectHint(sourceRect)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(autoEnterPip)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun enterPipMode(
        numerator: Int,
        denominator: Int,
        isPlaying: Boolean = currentIsPlaying,
        sourceRect: Rect? = currentSourceRect
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
        ) {
            return try {
                if (isInPictureInPictureMode) {
                    return true
                }
                enterPictureInPictureMode(
                    buildPipParams(numerator, denominator, isPlaying, sourceRect)
                )
            } catch (e: Exception) {
                e.printStackTrace()
                false
            }
        }
        return false
    }

    private fun updatePipParamsAndActions(isPlaying: Boolean = currentIsPlaying) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
        ) {
            try {
                setPictureInPictureParams(
                    buildPipParams(
                        currentNumerator,
                        currentDenominator,
                        isPlaying,
                        currentSourceRect
                    )
                )
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        if (currentIsPlaying) {
            updateKeepScreenOn(true)
        }
        if (autoEnterPip && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            updatePipParamsAndActions(currentIsPlaying)
        }
    }

    override fun onStop() {
        super.onStop()
        val inPip = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) isInPictureInPictureMode else false
        if (!inPip) {
            updateKeepScreenOn(false)
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // On Android 12+ (API 31+), setAutoEnterEnabled(true) + setSourceRectHint()
        // drives the smooth YouTube-style swipe-to-PiP transition automatically.
        // Calling enterPictureInPictureMode here as well causes a jarring double transition.
        if (autoEnterPip &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
        ) {
            val inPip = isInPictureInPictureMode
            if (!inPip) {
                enterPipMode(
                    currentNumerator,
                    currentDenominator,
                    currentIsPlaying,
                    currentSourceRect
                )
            }
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        if (!isInPictureInPictureMode) {
            if (currentIsPlaying) {
                updateKeepScreenOn(true)
            }
            if (autoEnterPip) {
                // Android resets autoEnterEnabled when leaving PiP, re-enable it immediately
                updatePipParamsAndActions(currentIsPlaying)
            }
        }
        pipChannel?.invokeMethod("onPipModeChanged", isInPictureInPictureMode)
    }

    private fun requestMediaAudioFocus(): Boolean {
        volumeControlStream = AudioManager.STREAM_MUSIC
        val manager = audioManager
            ?: (getSystemService(Context.AUDIO_SERVICE) as? AudioManager).also {
                audioManager = it
            }
            ?: return false
        return try {
            val result = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val focusReq = audioFocusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build()
                    )
                    .setAcceptsDelayedFocusGain(true)
                    .setOnAudioFocusChangeListener(audioFocusChangeListener)
                    .build()
                    .also { audioFocusRequest = it }
                manager.requestAudioFocus(focusReq)
            } else {
                @Suppress("DEPRECATION")
                manager.requestAudioFocus(
                    audioFocusChangeListener,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN
                )
            }
            result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } catch (e: Exception) {
            e.printStackTrace()
            false
        }
    }

    private fun abandonMediaAudioFocus() {
        val manager = audioManager ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                audioFocusRequest?.let { manager.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                manager.abandonAudioFocus(audioFocusChangeListener)
            }
        } catch (_: Exception) {}
    }

    private fun mapAudioEncoding(encoding: Int): String? {
        return when {
            encoding == AudioFormat.ENCODING_AC3 -> "ac3"
            encoding == AudioFormat.ENCODING_E_AC3 -> "eac3"
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                encoding == AudioFormat.ENCODING_E_AC3_JOC -> "eac3-joc"
            encoding == AudioFormat.ENCODING_DTS -> "dts"
            encoding == AudioFormat.ENCODING_DTS_HD -> "dts-hd"
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                encoding == AudioFormat.ENCODING_DOLBY_TRUEHD -> "truehd"
            else -> null
        }
    }

    private fun classifyAudioRoute(type: Int): String {
        return when {
            type == AudioDeviceInfo.TYPE_HDMI ||
                type == AudioDeviceInfo.TYPE_HDMI_ARC ||
                type == AudioDeviceInfo.TYPE_LINE_DIGITAL ||
                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    type == AudioDeviceInfo.TYPE_HDMI_EARC) -> "hdmi"
            type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                    type == AudioDeviceInfo.TYPE_HEARING_AID) ||
                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    (type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                        type == AudioDeviceInfo.TYPE_BLE_SPEAKER)) ||
                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    type == AudioDeviceInfo.TYPE_BLE_BROADCAST) -> "bluetooth"
            type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                type == AudioDeviceInfo.TYPE_USB_DEVICE ||
                type == AudioDeviceInfo.TYPE_LINE_ANALOG ||
                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                    type == AudioDeviceInfo.TYPE_USB_HEADSET) -> "wired"
            type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker"
            else -> "unknown"
        }
    }

    private fun routePriority(route: String): Int {
        return when (route) {
            "hdmi" -> 4
            "bluetooth" -> 3
            "wired" -> 2
            "speaker" -> 1
            else -> 0
        }
    }

    private fun pushAudioCapabilities() {
        mainHandler.post {
            try {
                pipChannel?.invokeMethod("onAudioCapabilitiesChanged", getAudioCapabilities())
            } catch (_: Exception) {}
        }
    }

    private fun registerAudioRouteCallbacks() {
        if (audioCallbacksRegistered) return
        val manager = audioManager
            ?: (getSystemService(Context.AUDIO_SERVICE) as? AudioManager).also {
                audioManager = it
            }
            ?: return
        try {
            val callback = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                    pushAudioCapabilities()
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                    pushAudioCapabilities()
                }
            }
            audioDeviceCallback = callback
            manager.registerAudioDeviceCallback(callback, mainHandler)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S_V2) {
                try {
                    val listener = object : Spatializer.OnSpatializerStateChangedListener {
                        override fun onSpatializerEnabledChanged(spat: Spatializer, enabled: Boolean) {
                            pushAudioCapabilities()
                        }

                        override fun onSpatializerAvailableChanged(spat: Spatializer, available: Boolean) {
                            pushAudioCapabilities()
                        }
                    }
                    spatializerListener = listener
                    manager.spatializer.addOnSpatializerStateChangedListener(
                        { r -> mainHandler.post(r) },
                        listener
                    )
                } catch (_: Exception) {}
            }
            audioCallbacksRegistered = true
        } catch (_: Exception) {}
    }

    private fun unregisterAudioRouteCallbacks() {
        if (!audioCallbacksRegistered) return
        val manager = audioManager
        if (manager != null) {
            try {
                audioDeviceCallback?.let { manager.unregisterAudioDeviceCallback(it) }
            } catch (_: Exception) {}
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S_V2) {
                try {
                    val listener = spatializerListener as? Spatializer.OnSpatializerStateChangedListener
                    if (listener != null) {
                        manager.spatializer.removeOnSpatializerStateChangedListener(listener)
                    }
                } catch (_: Exception) {}
            }
        }
        audioDeviceCallback = null
        spatializerListener = null
        audioCallbacksRegistered = false
    }

    private fun getAudioCapabilities(): Map<String, Any> {
        val encodings = mutableSetOf<String>()
        var maxChannelCount = 2
        var activeRoute = "speaker"
        var activeDeviceName = "Built-in Speaker"
        var hasDolbyAtmosDecoder = false
        var hasEac3Decoder = false
        var hasAc3Decoder = false
        var hasDtsDecoder = false
        var spatializerAvailable = false
        var spatializerEnabled = false
        var canSpatialize = false

        val manager = audioManager
            ?: (getSystemService(Context.AUDIO_SERVICE) as? AudioManager).also {
                audioManager = it
            }

        try {
            if (manager != null) {
                val mediaAttrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build()

                val routedDevices: List<AudioDeviceInfo> =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val direct = manager.getAudioDevicesForAttributes(mediaAttrs)
                        if (direct.isNotEmpty()) direct
                        else manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
                    } else {
                        manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
                    }

                var bestPriority = -1
                var primaryDevice: AudioDeviceInfo? = null
                for (device in routedDevices) {
                    if (device.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) continue
                    val route = classifyAudioRoute(device.type)
                    val prio = routePriority(route)
                    if (prio > bestPriority) {
                        bestPriority = prio
                        activeRoute = if (route == "unknown") "speaker" else route
                        primaryDevice = device
                    }
                }

                if (primaryDevice != null) {
                    val productName = primaryDevice.productName?.toString()?.trim().orEmpty()
                    activeDeviceName = if (productName.isNotEmpty()) {
                        productName
                    } else {
                        when (activeRoute) {
                            "hdmi" -> "HDMI / Soundbar"
                            "bluetooth" -> "Bluetooth Audio"
                            "wired" -> "Wired Headphones"
                            else -> "Built-in Speaker"
                        }
                    }
                }

                // Collect passthrough encodings only from the active routed class so
                // an idle HDMI port never reports Atmos passthrough for built-in speakers.
                for (device in routedDevices) {
                    if (device.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) continue
                    val route = classifyAudioRoute(device.type)
                    if (route != activeRoute && bestPriority > 1) continue
                    if (activeRoute == "hdmi") {
                        for (encoding in device.encodings) {
                            mapAudioEncoding(encoding)?.let { encodings.add(it) }
                        }
                    }
                    for (channels in device.channelCounts) {
                        if (channels > maxChannelCount) {
                            maxChannelCount = channels
                        }
                    }
                }

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && activeRoute == "hdmi") {
                    val profiles = manager.getDirectProfilesForAttributes(mediaAttrs)
                    for (profile in profiles) {
                        mapAudioEncoding(profile.format)?.let { encodings.add(it) }
                        for (mask in profile.channelMasks) {
                            val count = Integer.bitCount(mask)
                            if (count > maxChannelCount) {
                                maxChannelCount = count
                            }
                        }
                    }
                }

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S_V2) {
                    try {
                        val spatializer = manager.spatializer
                        spatializerAvailable =
                            spatializer.immersiveAudioLevel != Spatializer.SPATIALIZER_IMMERSIVE_LEVEL_NONE &&
                                spatializer.isAvailable
                        spatializerEnabled = spatializer.isEnabled
                        if (spatializerAvailable && spatializerEnabled) {
                            val test51Format = AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_5POINT1)
                                .setSampleRate(48000)
                                .build()
                            canSpatialize = spatializer.canBeSpatialized(mediaAttrs, test51Format)
                        }
                    } catch (_: Exception) {}
                }
            }
        } catch (_: Exception) {}

        try {
            val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
            for (info in codecList.codecInfos) {
                if (info.isEncoder) continue
                if (info.name.lowercase().contains("ffmpeg")) continue
                for (type in info.supportedTypes) {
                    when (type.lowercase()) {
                        "audio/eac3-joc" -> hasDolbyAtmosDecoder = true
                        "audio/eac3" -> hasEac3Decoder = true
                        "audio/ac3" -> hasAc3Decoder = true
                        "audio/vnd.dts", "audio/vnd.dts.hd" -> hasDtsDecoder = true
                    }
                }
            }
        } catch (_: Exception) {}

        return mapOf(
            "activeRoute" to activeRoute,
            "activeDeviceName" to activeDeviceName,
            "encodings" to encodings.sorted(),
            "maxChannelCount" to maxChannelCount,
            "hasDolbyAtmosDecoder" to hasDolbyAtmosDecoder,
            "hasEac3Decoder" to hasEac3Decoder,
            "hasAc3Decoder" to hasAc3Decoder,
            "hasDtsDecoder" to hasDtsDecoder,
            "spatializerAvailable" to spatializerAvailable,
            "spatializerEnabled" to spatializerEnabled,
            "canSpatialize" to canSpatialize,
        )
    }

    private fun openUnknownSourcesSettings(): Boolean {
        val candidates = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            candidates.add(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            )
        }
        candidates.add(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        )
        candidates.add(
            Intent(Settings.ACTION_SECURITY_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        )
        for (intent in candidates) {
            if (intent.resolveActivity(packageManager) != null) {
                try {
                    startActivity(intent)
                    return true
                } catch (_: Exception) {}
            }
        }
        return false
    }

    private fun tryStartInstallIntent(intent: Intent): Boolean {
        if (intent.resolveActivity(packageManager) == null) return false
        return try {
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun installWithPackageInstaller(file: File, result: MethodChannel.Result) {
        if (!installReceiverRegistered) {
            val filter = IntentFilter(ACTION_PACKAGE_INSTALL_RESULT)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(packageInstallReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(packageInstallReceiver, filter)
            }
            installReceiverRegistered = true
        }

        pendingInstallResult = result
        val packageInstaller = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL
        )
        val sessionId = packageInstaller.createSession(params)
        val session = packageInstaller.openSession(sessionId)
        try {
            FileInputStream(file).use { input ->
                session.openWrite("base.apk", 0, file.length()).use { output ->
                    input.copyTo(output)
                    session.fsync(output)
                }
            }
            val callbackIntent = Intent(ACTION_PACKAGE_INSTALL_RESULT).apply {
                setPackage(packageName)
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getBroadcast(
                this,
                sessionId,
                callbackIntent,
                flags
            )
            session.commit(pendingIntent.intentSender)
        } catch (e: Exception) {
            session.abandon()
            throw e
        }
    }

    private fun setupMediaSessionChannel() {
        PlaybackSessionBridge.setActionListener { action, positionMs ->
            val args = if (positionMs != null) {
                mapOf("action" to action, "positionMs" to positionMs)
            } else {
                mapOf("action" to action)
            }
            mediaSessionChannel?.invokeMethod("onMediaAction", args)
        }

        mediaSessionChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "showOrUpdate" -> {
                    val mediaId = call.argument<String>("mediaId")
                        ?: call.argument<String>("title")
                        ?: "tiviplayer_active"
                    val title = call.argument<String>("title") ?: "TiviPlayer"
                    val subtitle = call.argument<String>("subtitle") ?: ""
                    val artworkUrl = call.argument<String>("artworkUrl")
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: false
                    val isBuffering = call.argument<Boolean>("isBuffering") ?: false
                    val positionMs = (call.argument<Number>("positionMs") ?: 0L).toLong()
                    val durationMs = (call.argument<Number>("durationMs") ?: 0L).toLong()
                    val isLive = call.argument<Boolean>("isLive") ?: (durationMs <= 0L)

                    PlaybackSessionBridge.updateSnapshot(
                        MediaSessionSnapshot(
                            mediaId = mediaId,
                            title = title,
                            subtitle = subtitle,
                            artworkUrl = artworkUrl,
                            isPlaying = isPlaying,
                            isBuffering = isBuffering,
                            positionMs = positionMs,
                            durationMs = durationMs,
                            isLive = isLive,
                        )
                    )
                    ensureMediaSessionConnected()
                    result.success(true)
                }
                "updatePosition" -> {
                    val positionMs = (call.argument<Number>("positionMs") ?: 0L).toLong()
                    val durationMs = (call.argument<Number>("durationMs") ?: 0L).toLong()
                    PlaybackSessionBridge.updatePosition(positionMs, durationMs)
                    result.success(true)
                }
                "cancel" -> {
                    PlaybackSessionBridge.updateSnapshot(null)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun ensureMediaSessionConnected() {
        if (mediaControllerFuture != null) return
        try {
            val sessionToken = SessionToken(
                this,
                ComponentName(this, PlaybackSessionService::class.java)
            )
            mediaControllerFuture = MediaController.Builder(this, sessionToken).buildAsync()
        } catch (e: Exception) {
            e.printStackTrace()
            mediaControllerFuture = null
        }
    }

    override fun onDestroy() {
        PlaybackSessionBridge.setActionListener(null)
        mediaControllerFuture?.let {
            try {
                MediaController.releaseFuture(it)
            } catch (_: Exception) {}
        }
        mediaControllerFuture = null
        unregisterAudioRouteCallbacks()
        abandonMediaAudioFocus()
        updateKeepScreenOn(false)
        setWindowBrightness(-1f)
        try {
            unregisterReceiver(pipActionReceiver)
        } catch (_: Exception) {}
        if (installReceiverRegistered) {
            try {
                unregisterReceiver(packageInstallReceiver)
            } catch (_: Exception) {}
            installReceiverRegistered = false
        }
        super.onDestroy()
    }
}
