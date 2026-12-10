package io.github.rafaelvieiras.playheadtv.client

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackGroup
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.exoplayer.source.MergingMediaSource
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.ConcurrentHashMap

/**
 * The `playheadtv/media3` channel: the app's own Media3 player.
 *
 * The `video_player` plugin opens one media source per player, cannot take a
 * second (audio) source, does not expose a subtitle track, cannot be told a
 * read-ahead window, and reports none of the counters that say whether the
 * picture and the sound are keeping up (dropped frames, audio underruns). Those
 * are exactly what a television needs to be diagnosed, so the host builds the
 * player itself here, on the same Media3 version the plugin resolves.
 *
 * One [Session] per playback: its own texture the Dart side draws with a
 * `Texture` widget, its own player, its own state. `create` only answers once
 * the media is ready (or fails, or times out), so Dart can await it exactly as it
 * awaits the plugin's initialize.
 *
 * A source can be one URL carrying both tracks, two URLs (a plugin's `pair`
 * answer, merged into one timeline), or an asset of the app bundle.
 */
@UnstableApi
class Media3Players(
    private val context: Context,
    private val textures: TextureRegistry,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, CHANNEL)
    private val sessions = ConcurrentHashMap<Int, Session>()
    private var nextHandle = 1

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "create") {
            create(call, result)
            return
        }
        val handle = call.argument<Int>("handle")
        val session = if (handle == null) null else sessions[handle]
        if (session == null) {
            result.error("gone", "no playback with handle $handle", null)
            return
        }
        session.onCall(call, result)
    }

    private fun create(call: MethodCall, result: MethodChannel.Result) {
        val video = call.argument<String>("video")
        val audio = call.argument<String>("audio")
        val asset = call.argument<String>("asset")
        if (video.isNullOrEmpty() && asset.isNullOrEmpty()) {
            result.error("config", "create needs a video url or an asset", null)
            return
        }
        val handle = nextHandle++
        val session = Session(
            handle = handle,
            videoUrl = video,
            audioUrl = audio,
            assetName = asset,
            bufferMinMs = (call.argument<Number>("bufferMinMs")?.toLong() ?: 0L),
            bufferMaxMs = (call.argument<Number>("bufferMaxMs")?.toLong() ?: 0L),
        )
        sessions[handle] = session
        session.start(result)
    }

    private fun release(handle: Int) {
        sessions.remove(handle)
    }

    private inner class Session(
        private val handle: Int,
        private val videoUrl: String?,
        private val audioUrl: String?,
        private val assetName: String?,
        private val bufferMinMs: Long,
        private val bufferMaxMs: Long,
    ) {
        // A SurfaceProducer, not a SurfaceTexture: this Flutter's texture registry
        // hands out a producer whose surface the engine may replace, and the
        // engine presents its frames (the same path the `video_player` plugin
        // takes for its texture players).
        private val producer = textures.createSurfaceProducer()
        private val player: ExoPlayer = buildPlayer()
        private val main = Handler(Looper.getMainLooper())

        private var ready = false
        private var releaseDone = false
        private var ended = false
        private var failure: String? = null
        private var width = 0
        private var height = 0
        private var pending: MethodChannel.Result? = null

        // What the app cannot see anywhere else: a picture that drops frames and
        // a sound card that runs dry are a playback that is about to look wrong,
        // and neither shows up as an error.
        private var droppedFrames = 0
        private var audioUnderruns = 0

        /** The read-ahead window the app asked for, as Media3's load control. */
        private fun buildPlayer(): ExoPlayer {
            val builder = ExoPlayer.Builder(context)
            if (bufferMaxMs > 0 || bufferMinMs > 0) {
                // The app's tuning is "start once min is buffered, read up to
                // max". Media3 measures the same thing as four numbers; its
                // minimum buffer must not exceed the maximum, so the pair is
                // ordered before it is handed over.
                val max = maxOf(bufferMaxMs, bufferMinMs, MIN_BUFFER_MS)
                val min = minOf(bufferMaxMs.takeIf { it > 0 } ?: max, max)
                val start = minOf(maxOf(bufferMinMs, MIN_BUFFER_MS), min)
                val load = DefaultLoadControl.Builder()
                    .setBufferDurationsMs(
                        /* minBufferMs = */ min.toInt(),
                        /* maxBufferMs = */ max.toInt(),
                        /* bufferForPlaybackMs = */ start.toInt(),
                        /* bufferForPlaybackAfterRebufferMs = */ start.toInt(),
                    )
                    .build()
                builder.setLoadControl(load)
            }
            return builder.build()
        }

        private val ticker = object : Runnable {
            override fun run() {
                if (releaseDone) return
                emit()
                main.postDelayed(this, TICK_MS)
            }
        }

        init {
            producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() = bindSurface()

                override fun onSurfaceCleanup() {
                    player.setVideoSurface(null)
                }
            })
            bindSurface()
            // The app plays one thing at a time and fades the volumes of the two
            // crossfade players itself; a player that took audio focus would pause
            // the one fading out.
            player.setAudioAttributes(AudioAttributes.DEFAULT, /* handleAudioFocus= */ false)
            player.addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(state: Int) {
                    when (state) {
                        Player.STATE_READY -> {
                            ready = true
                            answer()
                            sendTracks()
                        }
                        Player.STATE_ENDED -> ended = true
                    }
                    emit()
                }

                override fun onIsPlayingChanged(isPlaying: Boolean) = emit()

                override fun onVideoSizeChanged(size: VideoSize) {
                    width = (size.width * size.pixelWidthHeightRatio).toInt()
                    height = size.height
                    emit()
                }

                override fun onPlayerError(error: PlaybackException) {
                    failure = error.errorCodeName + ": " + (error.message ?: "no description")
                    answer()
                    emit()
                }

                override fun onTracksChanged(tracks: Tracks) {
                    if (ready) sendTracks()
                }
            })
            player.addAnalyticsListener(object : AnalyticsListener {
                override fun onDroppedVideoFrames(
                    eventTime: AnalyticsListener.EventTime,
                    droppedFrames: Int,
                    elapsedMs: Long,
                ) {
                    // Media3 reports the running total of this playback, not a
                    // delta, so the newest number is the answer.
                    this@Session.droppedFrames = droppedFrames
                }

                override fun onAudioUnderrun(
                    eventTime: AnalyticsListener.EventTime,
                    bufferSize: Int,
                    bufferSizeMs: Long,
                    elapsedSinceLastFeedMs: Long,
                ) {
                    // The sink asked for samples and had none: audible as a click
                    // or a gap, invisible everywhere else.
                    audioUnderruns++
                }
            })
        }

        /** Points the player at the producer's current surface, when it has one. */
        private fun bindSurface() {
            producer.getSurface()?.let { player.setVideoSurface(it) }
        }

        fun start(result: MethodChannel.Result) {
            pending = result
            val factory = DefaultMediaSourceFactory(DefaultDataSource.Factory(context))
            val item = mediaItem()
            if (item == null) {
                failure = "the source could not be described"
                answer()
                emit()
                return
            }
            val audio = audioUrl
            player.setMediaSource(
                if (audio.isNullOrEmpty()) {
                    factory.createMediaSource(item)
                } else {
                    MergingMediaSource(
                        factory.createMediaSource(item),
                        factory.createMediaSource(MediaItem.fromUri(audio)),
                    )
                },
            )
            player.prepare()
            main.postDelayed(ticker, TICK_MS)
            main.postDelayed({
                if (!ready && failure == null) {
                    failure = "timed out waiting for the media"
                    answer()
                    emit()
                }
            }, READY_TIMEOUT_MS)
        }

        /** The one source: an app asset resolved to its bundle path, or a URL. */
        private fun mediaItem(): MediaItem? {
            val name = assetName
            if (!name.isNullOrEmpty()) {
                val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(name)
                return MediaItem.fromUri("asset:///$key")
            }
            val url = videoUrl
            return if (url.isNullOrEmpty()) null else MediaItem.fromUri(url)
        }

        /** Answers the pending `create` once, on ready, on failure or on timeout. */
        private fun answer() {
            val result = pending ?: return
            val problem = failure
            if (!ready && problem == null) return
            pending = null
            if (problem != null) {
                result.error("playback", problem, null)
            } else {
                // The tracks travel with the answer: they are known the moment
                // the media is, and a caller reading them right after an open
                // that returned must not depend on a later message arriving.
                result.success(
                    mapOf(
                        "handle" to handle,
                        "textureId" to producer.id(),
                        "audio" to audioTracks(),
                        "video" to videoTracks(),
                        "subtitle" to subtitleTracks(),
                    ),
                )
            }
        }

        fun onCall(call: MethodCall, result: MethodChannel.Result) {
            when (call.method) {
                "play" -> {
                    ended = false
                    player.play()
                    result.success(null)
                }
                "pause" -> {
                    player.pause()
                    result.success(null)
                }
                "seek" -> {
                    val ms = call.argument<Number>("positionMs")?.toLong() ?: 0L
                    ended = false
                    player.seekTo(ms.coerceAtLeast(0L))
                    result.success(null)
                }
                "setVolume" -> {
                    player.volume = (call.argument<Number>("volume")?.toFloat() ?: 1f).coerceIn(0f, 1f)
                    result.success(null)
                }
                "setLooping" -> {
                    player.repeatMode = if (call.argument<Boolean>("looping") == true) {
                        Player.REPEAT_MODE_ONE
                    } else {
                        Player.REPEAT_MODE_OFF
                    }
                    result.success(null)
                }
                "selectAudio" -> {
                    selectAudio(call.argument<List<Number>>("tracks") ?: emptyList())
                    result.success(null)
                }
                "selectSubtitles" -> {
                    selectSubtitles(call.argument<List<Number>>("tracks") ?: emptyList())
                    result.success(null)
                }
                "state" -> {
                    result.success(snapshot())
                }
                "stats" -> {
                    result.success(
                        mapOf(
                            "handle" to handle,
                            "dropped" to droppedFrames,
                            "audioUnderruns" to audioUnderruns,
                        ),
                    )
                }
                "dispose" -> {
                    release()
                    release(handle)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        /**
         * Plays one audio track (ExoPlayer plays one at a time), addressed the way
         * the app addresses it: the 0-based position within the reported list.
         */
        private fun selectAudio(tracks: List<Number>) {
            val group = groupOf(C.TRACK_TYPE_AUDIO) ?: return
            val chosen = tracks.firstOrNull()?.toInt()
            val builder = player.trackSelectionParameters.buildUpon()
            if (chosen == null || chosen < 0 || chosen >= group.length) {
                // An empty (or out of range) list means "no preference": the
                // engine's own default, which is the first audio track.
                builder.clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            } else {
                builder.setOverrideForType(TrackSelectionOverride(group, chosen))
            }
            player.trackSelectionParameters = builder.build()
        }

        /**
         * Records which subtitle track the app wants and turns text rendering on
         * or off with it. Nothing in this session draws the cues: the app paints
         * its own overlays, and a caption renderer here would draw over the
         * picture without the app knowing. Selecting a track therefore says what
         * the app would show, and the app shows it.
         */
        private fun selectSubtitles(tracks: List<Number>) {
            val group = groupOf(C.TRACK_TYPE_TEXT) ?: return
            val chosen = tracks.firstOrNull()?.toInt()
            val builder = player.trackSelectionParameters.buildUpon()
            if (chosen == null || chosen < 0 || chosen >= group.length) {
                builder.clearOverridesOfType(C.TRACK_TYPE_TEXT)
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            } else {
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                builder.setOverrideForType(TrackSelectionOverride(group, chosen))
            }
            player.trackSelectionParameters = builder.build()
        }

        private fun groupOf(type: Int): TrackGroup? {
            for (group in player.currentTracks.groups) {
                if (group.type == type) return group.mediaTrackGroup
            }
            return null
        }

        private fun sendTracks() {
            post(
                "tracks",
                mapOf(
                    "handle" to handle,
                    "audio" to audioTracks(),
                    "video" to videoTracks(),
                    "subtitle" to subtitleTracks(),
                ),
            )
        }

        private fun audioTracks(): List<Map<String, Any?>> = tracksOf(C.TRACK_TYPE_AUDIO) { format ->
            mapOf(
                "language" to format.language,
                "label" to format.label,
                "codec" to (format.sampleMimeType ?: ""),
                "channels" to format.channelCount,
                "sampleRate" to format.sampleRate,
                "bitrate" to unsetToZero(format.bitrate),
            )
        }

        private fun videoTracks(): List<Map<String, Any?>> = tracksOf(C.TRACK_TYPE_VIDEO) { format ->
            mapOf(
                "codec" to (format.sampleMimeType ?: ""),
                "width" to format.width,
                "height" to format.height,
                "frameRate" to format.frameRate.toDouble(),
                "bitrate" to unsetToZero(format.bitrate),
            )
        }

        private fun subtitleTracks(): List<Map<String, Any?>> = tracksOf(C.TRACK_TYPE_TEXT) { format ->
            mapOf(
                "language" to format.language,
                "label" to format.label,
            )
        }

        private fun tracksOf(type: Int, build: (androidx.media3.common.Format) -> Map<String, Any?>): List<Map<String, Any?>> {
            val out = ArrayList<Map<String, Any?>>()
            for (group in player.currentTracks.groups) {
                if (group.type != type) continue
                for (i in 0 until group.length) {
                    if (!group.isTrackSupported(i)) continue
                    out.add(build(group.getTrackFormat(i)))
                }
            }
            return out
        }

        private fun unsetToZero(value: Int): Int = if (value == C.LENGTH_UNSET.toInt()) 0 else value

        private fun snapshot(): Map<String, Any?> = mapOf(
            "handle" to handle,
            "ready" to ready,
            "position" to player.currentPosition.coerceAtLeast(0L),
            "buffered" to player.bufferedPosition.coerceAtLeast(0L),
            "duration" to if (player.duration == C.TIME_UNSET) 0L else player.duration,
            "playing" to player.isPlaying,
            "buffering" to (player.playbackState == Player.STATE_BUFFERING),
            "ended" to ended,
            "width" to width,
            "height" to height,
            "error" to failure,
            "dropped" to droppedFrames,
            "audioUnderruns" to audioUnderruns,
        )

        private fun emit() = post("event", snapshot())

        private fun post(method: String, payload: Map<String, Any?>) {
            if (releaseDone) return
            channel.invokeMethod(method, payload)
        }

        private fun release() {
            if (releaseDone) return
            releaseDone = true
            main.removeCallbacksAndMessages(null)
            runCatching {
                player.setVideoSurface(null)
                player.release()
                producer.release()
            }
        }
    }

    private companion object {
        const val CHANNEL = "playheadtv/media3"
        const val TICK_MS = 200L
        const val READY_TIMEOUT_MS = 25_000L

        /** Below this a read-ahead window is not a window, it is a stutter. */
        const val MIN_BUFFER_MS = 1_500L
    }
}
