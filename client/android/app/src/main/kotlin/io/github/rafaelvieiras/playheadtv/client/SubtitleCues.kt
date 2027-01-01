package io.github.rafaelvieiras.playheadtv.client

import android.graphics.Bitmap
import androidx.media3.common.text.Cue
import java.io.ByteArrayOutputStream

/**
 * Turns Media3's active cues into a MethodChannel-safe payload for the Dart
 * subtitle overlay. Text cues carry their text; image cues (PGS/VobSub) carry
 * a PNG plus their pixel size. Empty cues are sent too: they clear the
 * previous caption.
 */
internal fun encodeSubtitleCues(cues: List<Cue>): List<Map<String, Any?>> {
    val out = ArrayList<Map<String, Any?>>()
    for (cue in cues) {
        val text = cue.text?.toString()
        if (!text.isNullOrBlank()) {
            out.add(mapOf("text" to text))
        }
        val bitmap = cue.bitmap
        if (bitmap != null) {
            val stream = ByteArrayOutputStream()
            if (bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)) {
                out.add(
                    mapOf(
                        "image" to stream.toByteArray(),
                        "width" to bitmap.width,
                        "height" to bitmap.height,
                    ),
                )
            }
        }
    }
    return out
}
