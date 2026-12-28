package io.github.rafaelvieiras.playheadtv.client

import android.app.UiModeManager
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var linksChannel: MethodChannel? = null

    private fun initialWatchLink(): String? {
        val data = intent?.data ?: return null
        if (data.scheme != "playheadtv" || data.host != "watch") return null
        return data.toString()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Deep link from the browser CTA ("Continue watching in the app").
        // The URI is validated again in Dart; here it only travels untouched.
        linksChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "playheadtv/links",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "getInitialLink") {
                    result.success(initialWatchLink())
                } else {
                    result.notImplemented()
                }
            }
        }
        // Tells the pairing flow whether this is a TV and what to call it: Dart
        // cannot tell Android TV from a phone, and the hostname is just "localhost".
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "playheadtv/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "info") {
                    val ui = getSystemService(UI_MODE_SERVICE) as? UiModeManager
                    // Two independent signals: the UI mode, which reports how the
                    // system wants apps presented, and the package features, which
                    // is how a store classifies the device. A box whose UI mode
                    // reads as something else still says leanback or television,
                    // and getting this wrong hands a television the phone layout.
                    val tv = ui?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
                        packageManager.hasSystemFeature(PackageManager.FEATURE_TELEVISION)
                    result.success(mapOf("tv" to tv, "model" to (Build.MODEL ?: "")))
                } else {
                    result.notImplemented()
                }
            }
        // Leveling: measures how loud a piece of a stream is, on the device,
        // with the same decoders playback uses (see LoudnessChannel.kt).
        LoudnessChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        // A plugin's `pair` answer is two addresses; the `video_player` plugin
        // opens one per player, so the app builds that player here.
        PairedVideos(applicationContext, flutterEngine.renderer, flutterEngine.dartExecutor.binaryMessenger)
        // The app's own Media3 player (see Media3Players.kt): one source or a
        // pair, with the read-ahead window and the counters the plugin cannot
        // give. Its engine is opt-in until a device has approved it.
        Media3Players(applicationContext, flutterEngine.renderer, flutterEngine.dartExecutor.binaryMessenger)
        // Whether this device can decode a format at all, asked before a player
        // is built for it (see CodecProbe.kt and lib/video/playback_capability.dart).
        CodecProbe(flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        maybeRunLoudnessProbe(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        maybeRunLoudnessProbe(intent)
        val data = intent.data
        if (data != null && data.scheme == "playheadtv" && data.host == "watch") {
            linksChannel?.invokeMethod("link", data.toString())
        }
    }

    /**
     * Validation hook for the loudness work: `am start ... --es probe_jobs`
     * measures the given items without playing them and logs the result. The
     * app behaves exactly as before when the extras are absent.
     *
     * `probe_mode` picks the reader: `media3` decodes where playback is (it can
     * seek, so `offset` means the point being watched), anything else decodes
     * the head of the file with MediaExtractor.
     *
     * The server and its key come from the settings this app already stored, so
     * no credential ever travels through a command line.
     */
    private fun maybeRunLoudnessProbe(intent: Intent?) {
        // `probe_mode=effect` answers a different question: how much a platform
        // audio effect changes the output. It plays for real and needs only a
        // URL, so it runs before the stored connection is read.
        if (intent?.getStringExtra("probe_mode") == "effect") {
            val url = intent.getStringExtra("probe_url") ?: return
            val gainMb = intent.getStringExtra("probe_effect")?.toIntOrNull() ?: 0
            val seconds = intent.getStringExtra("probe_seconds")?.toDoubleOrNull() ?: 12.0
            // `probe_global=1` asks the different question: can the effect go on
            // the output mix (session 0) instead of the player's own session? A
            // global pre-amp would boost everything without touching the player.
            val global = intent.getStringExtra("probe_global") in listOf("1", "true")
            EffectProbe.run(applicationContext, url, gainMb, seconds, global)
            return
        }
        // `probe_jobs` is `id:offset;id:offset;...` so a job can never be paired
        // with the wrong offset.
        val jobs = intent?.getStringExtra("probe_jobs")
            ?.split(";")
            ?.mapNotNull { entry ->
                val i = entry.indexOf(':')
                if (i <= 0) return@mapNotNull null
                val off = entry.substring(i + 1).toDoubleOrNull() ?: return@mapNotNull null
                entry.substring(0, i) to off
            }
            ?.filter { it.first.isNotBlank() }
            ?: return
        val prefs = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
        // SettingsService stores the connection under `connection_<key>`.
        val base = intent.getStringExtra("probe_base")
            ?: prefs.getString("flutter.connection_jellyfin_url", null)
            ?: prefs.getString("flutter.jellyfin_url", null)
            ?: return
        val key = intent.getStringExtra("probe_key")
            ?: prefs.getString("flutter.connection_jellyfin_api_key", null)
            ?: prefs.getString("flutter.jellyfin_api_key", null)
            ?: return
        val seconds = intent.getStringExtra("probe_seconds")?.toDoubleOrNull() ?: 30.0
        val mode = intent.getStringExtra("probe_mode") ?: "extractor"
        if (mode == "media3") {
            Media3Probe.runFromIntent(applicationContext, jobs, seconds, base.trimEnd('/'), key)
        } else {
            LoudnessProbe.runFromIntent(applicationContext, jobs, seconds, base.trimEnd('/'), key)
        }
    }
}
