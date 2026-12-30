package com.app.tvplayer.tv_player_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.CommandButton
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture

/** Immutable playback snapshot pushed from Flutter to the Media3 session. */
data class MediaSessionSnapshot(
    val mediaId: String,
    val title: String,
    val subtitle: String,
    val artworkUrl: String?,
    val isPlaying: Boolean,
    val isBuffering: Boolean,
    val positionMs: Long,
    val durationMs: Long,
    val isLive: Boolean,
    val updatedAtElapsedMs: Long = SystemClock.elapsedRealtime(),
)

/**
 * In-process bridge connecting TiViPlayer's active Flutter playback engine
 * (`libmpv` or `ExoPlayer/Media3`) to [PlaybackSessionService] so Android 13–16+
 * System UI, lock screen, and connected Bluetooth/headset controls always reflect
 * the live playback state regardless of which decoder/engine is active.
 */
object PlaybackSessionBridge {
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    var latestSnapshot: MediaSessionSnapshot? = null
        private set

    @Volatile
    private var activeService: PlaybackSessionService? = null

    @Volatile
    private var actionListener: ((String, Long?) -> Unit)? = null

    fun attachService(service: PlaybackSessionService) {
        activeService = service
        service.applySnapshot(latestSnapshot)
    }

    fun detachService(service: PlaybackSessionService) {
        if (activeService === service) {
            activeService = null
        }
    }

    fun setActionListener(listener: ((String, Long?) -> Unit)?) {
        actionListener = listener
    }

    fun updateSnapshot(snapshot: MediaSessionSnapshot?) {
        latestSnapshot = snapshot
        mainHandler.post {
            activeService?.applySnapshot(snapshot)
        }
    }

    fun updatePosition(positionMs: Long, durationMs: Long) {
        val current = latestSnapshot ?: return
        val updated = current.copy(
            positionMs = positionMs.coerceAtLeast(0L),
            durationMs = durationMs.coerceAtLeast(0L),
            updatedAtElapsedMs = SystemClock.elapsedRealtime(),
        )
        latestSnapshot = updated
        mainHandler.post {
            activeService?.applySnapshot(updated)
        }
    }

    fun dispatchAction(action: String, positionMs: Long? = null) {
        mainHandler.post {
            actionListener?.invoke(action, positionMs)
        }
    }
}

/**
 * Jetpack Media3 [MediaSessionService] backing TiViPlayer's system media
 * notification, lock screen controls, and hardware media key integration.
 *
 * Uses [DefaultMediaNotificationProvider] (which renders via
 * `MediaStyleNotificationHelper.MediaStyle(session)` on Android 13–16+ and
 * legacy devices) with zero manual `NotificationCompat.Action` buttons.
 */
@OptIn(UnstableApi::class)
class PlaybackSessionService : MediaSessionService() {

    companion object {
        const val CHANNEL_ID = "tiviplayer_media_playback"
        const val NOTIFICATION_ID = 1001
        const val SEEK_STEP_MS = 5_000L
        const val ACTION_STOP = "com.app.tvplayer.action.STOP"

        private val CUSTOM_COMMAND_STOP = SessionCommand(ACTION_STOP, Bundle.EMPTY)
    }

    private lateinit var bridgePlayer: BridgeMediaPlayer
    private var mediaSession: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        ensureSilentNotificationChannel()

        bridgePlayer = BridgeMediaPlayer(Looper.getMainLooper())

        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val sessionActivity = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val buttonPreferences = buildMediaButtonPreferences()

        mediaSession = MediaSession.Builder(this, bridgePlayer)
            .setId("tiviplayer_main_session")
            .setSessionActivity(sessionActivity)
            .setCallback(PlaybackSessionCallback(buttonPreferences))
            .setMediaButtonPreferences(buttonPreferences)
            .build()

        val notificationProvider = DefaultMediaNotificationProvider.Builder(this)
            .setNotificationId(NOTIFICATION_ID)
            .setChannelId(CHANNEL_ID)
            .setChannelName(R.string.media_notification_channel_name)
            .build()
            .apply {
                setSmallIcon(R.drawable.ic_stat_tiviplayer)
            }
        setMediaNotificationProvider(notificationProvider)

        PlaybackSessionBridge.attachService(this)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? {
        return mediaSession
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val snapshot = PlaybackSessionBridge.latestSnapshot
        if (snapshot == null || !snapshot.isPlaying) {
            pauseAllPlayersAndStopSelf()
        }
    }

    override fun onDestroy() {
        PlaybackSessionBridge.detachService(this)
        mediaSession?.run {
            player.release()
            release()
        }
        mediaSession = null
        super.onDestroy()
    }

    fun applySnapshot(snapshot: MediaSessionSnapshot?) {
        if (!::bridgePlayer.isInitialized) return
        bridgePlayer.updateFromSnapshot(snapshot)
    }

    private fun ensureSilentNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.media_notification_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = getString(R.string.media_notification_channel_description)
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildMediaButtonPreferences(): List<CommandButton> {
        val rewind5Button = CommandButton.Builder(CommandButton.ICON_SKIP_BACK_5)
            .setDisplayName("Rewind 5s")
            .setPlayerCommand(Player.COMMAND_SEEK_BACK)
            .setSlots(CommandButton.SLOT_BACK)
            .setEnabled(true)
            .build()

        val forward5Button = CommandButton.Builder(CommandButton.ICON_SKIP_FORWARD_5)
            .setDisplayName("Forward 5s")
            .setPlayerCommand(Player.COMMAND_SEEK_FORWARD)
            .setSlots(CommandButton.SLOT_FORWARD)
            .setEnabled(true)
            .build()

        val stopButton = CommandButton.Builder(CommandButton.ICON_STOP)
            .setDisplayName("Stop")
            .setSessionCommand(CUSTOM_COMMAND_STOP)
            .setSlots(CommandButton.SLOT_OVERFLOW)
            .setEnabled(true)
            .build()

        return listOf(rewind5Button, forward5Button, stopButton)
    }

    private inner class PlaybackSessionCallback(
        private val buttonPreferences: List<CommandButton>,
    ) : MediaSession.Callback {

        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): MediaSession.ConnectionResult {
            val sessionCommands = MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS
                .buildUpon()
                .add(CUSTOM_COMMAND_STOP)
                .build()

            return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                .setAvailableSessionCommands(sessionCommands)
                .setAvailablePlayerCommands(MediaSession.ConnectionResult.DEFAULT_PLAYER_COMMANDS)
                .setMediaButtonPreferences(buttonPreferences)
                .build()
        }

        override fun onCustomCommand(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
            customCommand: SessionCommand,
            args: Bundle,
        ): ListenableFuture<SessionResult> {
            if (customCommand.customAction == ACTION_STOP) {
                PlaybackSessionBridge.updateSnapshot(null)
                PlaybackSessionBridge.dispatchAction("stop")
                return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
            }
            return super.onCustomCommand(session, controller, customCommand, args)
        }
    }

    /**
     * Lightweight [SimpleBasePlayer] adapter exposing TiViPlayer's active
     * Flutter playback engine state and forwarding transport commands cleanly.
     */
    private class BridgeMediaPlayer(looper: Looper) : SimpleBasePlayer(looper) {

        private var snapshot: MediaSessionSnapshot? = null

        private val mediaAudioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()

        fun updateFromSnapshot(newSnapshot: MediaSessionSnapshot?) {
            snapshot = newSnapshot
            invalidateState()
        }

        private fun buildAvailableCommands(current: MediaSessionSnapshot?): Player.Commands {
            val builder = Player.Commands.Builder().addAll(
                Player.COMMAND_PLAY_PAUSE,
                Player.COMMAND_PREPARE,
                Player.COMMAND_STOP,
                Player.COMMAND_SEEK_BACK,
                Player.COMMAND_SEEK_FORWARD,
                Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
                Player.COMMAND_GET_METADATA,
                Player.COMMAND_GET_MEDIA_ITEMS_METADATA,
                Player.COMMAND_GET_TIMELINE,
            )
            if (current != null && !current.isLive && current.durationMs > 0L) {
                builder.add(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)
            }
            return builder.build()
        }

        private fun currentEstimatedPositionMs(current: MediaSessionSnapshot): Long {
            val base = current.positionMs.coerceAtLeast(0L)
            val estimated = if (current.isPlaying && !current.isBuffering) {
                base + (SystemClock.elapsedRealtime() - current.updatedAtElapsedMs).coerceAtLeast(0L)
            } else {
                base
            }
            return if (!current.isLive && current.durationMs > 0L) {
                estimated.coerceIn(0L, current.durationMs)
            } else {
                estimated
            }
        }

        override fun getState(): State {
            val current = snapshot
            val commands = buildAvailableCommands(current)

            if (current == null) {
                return State.Builder()
                    .setAvailableCommands(commands)
                    .setAudioAttributes(mediaAudioAttributes)
                    .setSeekBackIncrementMs(SEEK_STEP_MS)
                    .setSeekForwardIncrementMs(SEEK_STEP_MS)
                    .setPlaylist(emptyList())
                    .setPlaybackState(Player.STATE_IDLE)
                    .setPlayWhenReady(false, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
                    .setIsLoading(false)
                    .build()
            }

            val artworkUri = current.artworkUrl
                ?.trim()
                ?.takeIf { it.startsWith("http://", ignoreCase = true) || it.startsWith("https://", ignoreCase = true) }
                ?.let { runCatching { Uri.parse(it) }.getOrNull() }

            val metadata = MediaMetadata.Builder()
                .setTitle(current.title)
                .setDisplayTitle(current.title)
                .setArtist(current.subtitle)
                .apply {
                    if (artworkUri != null) {
                        setArtworkUri(artworkUri)
                    }
                }
                .build()

            val mediaItem = MediaItem.Builder()
                .setMediaId(current.mediaId)
                .setMediaMetadata(metadata)
                .build()

            val isVod = !current.isLive && current.durationMs > 0L
            val itemData = MediaItemData.Builder(current.mediaId)
                .setMediaItem(mediaItem)
                .setMediaMetadata(metadata)
                .setIsSeekable(true)
                .setIsDynamic(!isVod)
                .setDurationUs(if (isVod) current.durationMs * 1000L else C.TIME_UNSET)
                .build()

            val stateBuilder = State.Builder()
                .setAvailableCommands(commands)
                .setAudioAttributes(mediaAudioAttributes)
                .setSeekBackIncrementMs(SEEK_STEP_MS)
                .setSeekForwardIncrementMs(SEEK_STEP_MS)
                .setPlaylist(listOf(itemData))
                .setCurrentMediaItemIndex(0)
                .setPlaybackState(if (current.isBuffering) Player.STATE_BUFFERING else Player.STATE_READY)
                .setPlayWhenReady(current.isPlaying, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
                .setIsLoading(current.isBuffering)

            if (isVod) {
                stateBuilder.setContentPositionMs(currentEstimatedPositionMs(current))
            }

            return stateBuilder.build()
        }

        override fun handlePrepare(): ListenableFuture<*> {
            return Futures.immediateVoidFuture()
        }

        override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
            val current = snapshot
            if (current != null) {
                snapshot = current.copy(
                    isPlaying = playWhenReady,
                    positionMs = currentEstimatedPositionMs(current),
                    updatedAtElapsedMs = SystemClock.elapsedRealtime(),
                )
            }
            PlaybackSessionBridge.dispatchAction(if (playWhenReady) "play" else "pause")
            return Futures.immediateVoidFuture()
        }

        override fun handleStop(): ListenableFuture<*> {
            snapshot = null
            PlaybackSessionBridge.updateSnapshot(null)
            PlaybackSessionBridge.dispatchAction("stop")
            return Futures.immediateVoidFuture()
        }

        override fun handleSeek(
            mediaItemIndex: Int,
            positionMs: Long,
            seekCommand: Int,
        ): ListenableFuture<*> {
            val current = snapshot
            when (seekCommand) {
                Player.COMMAND_SEEK_BACK -> {
                    if (current != null) {
                        val nextPos = (currentEstimatedPositionMs(current) - SEEK_STEP_MS).coerceAtLeast(0L)
                        snapshot = current.copy(
                            positionMs = nextPos,
                            updatedAtElapsedMs = SystemClock.elapsedRealtime(),
                        )
                    }
                    PlaybackSessionBridge.dispatchAction("rewind5")
                }

                Player.COMMAND_SEEK_FORWARD -> {
                    if (current != null) {
                        val rawPos = currentEstimatedPositionMs(current) + SEEK_STEP_MS
                        val nextPos = if (!current.isLive && current.durationMs > 0L) {
                            rawPos.coerceAtMost(current.durationMs)
                        } else {
                            rawPos
                        }
                        snapshot = current.copy(
                            positionMs = nextPos,
                            updatedAtElapsedMs = SystemClock.elapsedRealtime(),
                        )
                    }
                    PlaybackSessionBridge.dispatchAction("forward5")
                }

                else -> {
                    val safePos = if (current != null && !current.isLive && current.durationMs > 0L) {
                        positionMs.coerceIn(0L, current.durationMs)
                    } else {
                        positionMs.coerceAtLeast(0L)
                    }
                    if (current != null) {
                        snapshot = current.copy(
                            positionMs = safePos,
                            updatedAtElapsedMs = SystemClock.elapsedRealtime(),
                        )
                    }
                    PlaybackSessionBridge.dispatchAction("seekTo", safePos)
                }
            }
            return Futures.immediateVoidFuture()
        }
    }
}
