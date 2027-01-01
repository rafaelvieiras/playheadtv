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
import androidx.media3.common.text.CueGroup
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

    /** One reported track and the group it came from (see [refreshReportedTracks]). */
    private data class ReportedTrack(
        val group: TrackGroup,
        val trackIndex: Int,
        val format: androidx.media3.common.Format,
    )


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
        videoUrl: String?,
        audioUrl: String?,
        assetName: String?,
        bufferMinMs: Long,
        bufferMaxMs: Long,
    ) {
        // Mutable so one session can be pointed at another source instead of
        // being torn down: that is the two-player pool (the app keeps exactly
        // two of these alive for the whole session).
        private var videoUrl: String? = videoUrl
        private var audioUrl: String? = audioUrl
        private var assetName: String? = assetName

        // Media3 reads its load control when the player is built, so a window the
        // app asks for at reopen lands in the *next* player, not this one.
        private val bufferMinMs = bufferMinMs
        private val bufferMaxMs = bufferMaxMs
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
        private var droppedTotal = 0
        private var droppedBase = 0
        private var tickerStarted = false
        private var audioUnderruns = 0

        private var reportedAudio: List<ReportedTrack> = emptyList()
        private var reportedSubtitle: List<ReportedTrack> = emptyList()

        /** Rebuilds the stable reported track lists that selectAudio/selectSubtitles address. */
        private fun refreshReportedTracks() {
            val audio = ArrayList<ReportedTrack>()
            val subtitle = ArrayList<ReportedTrack>()
            for (group in player.currentTracks.groups) {
                if (group.type != C.TRACK_TYPE_AUDIO && group.type != C.TRACK_TYPE_TEXT) continue
                for (i in 0 until group.length) {
                    if (!group.isTrackSupported(i)) continue
                    val ref = ReportedTrack(group.mediaTrackGroup, i, group.getTrackFormat(i))
                    if (group.type == C.TRACK_TYPE_AUDIO) audio.add(ref) else subtitle.add(ref)
                }
            }
            reportedAudio = audio
            reportedSubtitle = subtitle
        }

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
                // A session given another source may go straight from READY to
                // READY, so the state listener does not always fire: the answer
                // the app is awaiting is completed here instead of waiting for the
                // ready timeout. Cheap, and it only runs while an open is pending.
                if (pending != null && !ready && failure == null &&
                    player.playbackState == Player.STATE_READY
                ) {
                    ready = true
                    answer()
                    sendTracks()
                }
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

                override fun onCues(cueGroup: CueGroup) {
                    sendCues(cueGroup.cues)
                }
            })
            player.addAnalyticsListener(object : AnalyticsListener {
                override fun onDroppedVideoFrames(
                    eventTime: AnalyticsListener.EventTime,
                    droppedFrames: Int,
                    elapsedMs: Long,
                ) {
                    // Media3 reports the running total of this playback, not a
                    // delta, so the newest number is the answer. A session reused
                    // for another source subtracts what the earlier ones cost.
                    droppedTotal = droppedFrames
                    this@Session.droppedFrames = (droppedFrames - droppedBase).coerceAtLeast(0)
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

        /**
         * Points this session at another source, keeping the ExoPlayer instance,
         * its surface and its texture: the pool's whole reason to exist. Answers
         * like [start] — only once the media is ready, so Dart can await it.
         */
        private fun reopen(call: MethodCall, result: MethodChannel.Result) {
            if (pending != null) {
                result.error("busy", "the player is still opening the previous source", null)
                return
            }
            val video = call.argument<String>("video")
            val audio = call.argument<String>("audio")
            val asset = call.argument<String>("asset")
            if (video.isNullOrEmpty() && asset.isNullOrEmpty()) {
                result.error("config", "reopen needs a video url or an asset", null)
                return
            }
            videoUrl = video
            audioUrl = audio
            assetName = asset
            // A new media item is a new playback for the counters: keep what the
            // player reported until now out of the answer.
            droppedBase = droppedTotal
            droppedFrames = 0
            audioUnderruns = 0
            ready = false
            ended = false
            failure = null
            width = 0
            height = 0
            start(result)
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
            // One ticker per session, however many sources it plays: posting it
            // again on a reopen would double every sample.
            if (!tickerStarted) {
                tickerStarted = true
                main.postDelayed(ticker, TICK_MS)
            }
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
                refreshReportedTracks()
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
                "reopen" -> reopen(call, result)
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
         * The position resolves to the (group, track) it was listed from.
         */
        private fun selectAudio(tracks: List<Number>) {
            refreshReportedTracks()
            val chosen = tracks.firstOrNull()?.toInt()
            val builder = player.trackSelectionParameters.buildUpon()
            builder.clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            val ref = reportedAudio.getOrNull(chosen ?: -1)
            if (ref != null) {
                builder.setOverrideForType(TrackSelectionOverride(ref.group, ref.trackIndex))
            }
            // An empty (or out of range) list means "no preference": the
            // engine's own default, which is the first audio track.
            player.trackSelectionParameters = builder.build()
        }

        /**
         * Records which subtitle track the app wants and turns text selection on
         * or off with it. Nothing in this session draws the cues into the
         * texture surface: the player listener forwards each CueGroup to Dart
         * and the app paints it over the video. An empty list (or no text group
         * at all) still disables the text track type.
         */
        private fun selectSubtitles(tracks: List<Number>) {
            refreshReportedTracks()
            val chosen = tracks.firstOrNull()?.toInt()
            val builder = player.trackSelectionParameters.buildUpon()
            builder.clearOverridesOfType(C.TRACK_TYPE_TEXT)
            val ref = reportedSubtitle.getOrNull(chosen ?: -1)
            if (ref == null) {
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            } else {
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                builder.setOverrideForType(TrackSelectionOverride(ref.group, ref.trackIndex))
            }
            player.trackSelectionParameters = builder.build()
        }

        private fun sendCues(cues: List<androidx.media3.common.text.Cue>) {
            post(
                "cues",
                mapOf(
                    "handle" to handle,
                    "cues" to encodeSubtitleCues(cues),
                ),
            )
        }

        private fun sendTracks() {
            refreshReportedTracks()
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

        private fun audioTracks(): List<Map<String, Any?>> = reportedAudio.map { ref ->
            val format = ref.format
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

        private fun subtitleTracks(): List<Map<String, Any?>> = reportedSubtitle.map { ref ->
            val format = ref.format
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
