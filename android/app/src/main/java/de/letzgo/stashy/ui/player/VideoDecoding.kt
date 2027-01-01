@file:OptIn(UnstableApi::class)

package de.letzgo.stashy.ui.player

import android.content.Context
import android.os.Handler
import androidx.annotation.OptIn
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.container.NalUnitUtil
import androidx.media3.exoplayer.DecoderReuseEvaluation
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener
import kotlin.math.abs

/**
 * Renderers for a player that is handed from title to title. ExoPlayer keeps the video decoder
 * for the next title when its picture is not larger. Some Android TV decoders then go on writing
 * into the old, wider frame without reporting a new size: a 4:3 video sits at the left and the
 * rest shows the previous video or plain green. A new picture size gets a new decoder here.
 */
class StashRenderersFactory(context: Context) : DefaultRenderersFactory(context) {
    override fun buildVideoRenderers(
        context: Context,
        extensionRendererMode: Int,
        mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean,
        eventHandler: Handler,
        eventListener: VideoRendererEventListener,
        allowedVideoJoiningTimeMs: Long,
        out: ArrayList<Renderer>,
    ) {
        out += FreshDecoderVideoRenderer(
            MediaCodecVideoRenderer.Builder(context)
                .setCodecAdapterFactory(codecAdapterFactory)
                .setMediaCodecSelector(mediaCodecSelector)
                .setAllowedJoiningTimeMs(allowedVideoJoiningTimeMs)
                .setEnableDecoderFallback(enableDecoderFallback)
                .setEventHandler(eventHandler)
                .setEventListener(eventListener)
                .setMaxDroppedFramesToNotify(MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY),
        )
    }
}

private class FreshDecoderVideoRenderer(builder: Builder) : MediaCodecVideoRenderer(builder) {
    override fun canReuseCodec(codecInfo: MediaCodecInfo, oldFormat: Format, newFormat: Format): DecoderReuseEvaluation {
        val evaluation = super.canReuseCodec(codecInfo, oldFormat, newFormat)
        if (evaluation.result == DecoderReuseEvaluation.REUSE_RESULT_NO || (oldFormat.width == newFormat.width && oldFormat.height == newFormat.height)) return evaluation
        return DecoderReuseEvaluation(
            codecInfo.name, oldFormat, newFormat,
            DecoderReuseEvaluation.REUSE_RESULT_NO, DecoderReuseEvaluation.DISCARD_REASON_VIDEO_RESOLUTION_CHANGED,
        )
    }
}

/**
 * The picture inside a decoded frame: its display size, and which share of the frame it covers
 * from the top left (1 / 1 = all of it, the normal case).
 */
data class VideoPicture(val width: Int, val height: Int, val shareX: Float = 1f, val shareY: Float = 1f) {
    val fillsFrame: Boolean get() = shareX == 1f && shareY == 1f

    companion object {
        /**
         * [frameW] × [frameH] is what the decoder reports. [codedW] × [codedH] is the size written
         * in the video itself (null when unknown). A frame that is larger and of another shape is a
         * decoder that leaves out the crop: only the part at the top left is picture.
         */
        fun of(frameW: Int, frameH: Int, pixelRatio: Float, codedW: Int?, codedH: Int?): VideoPicture {
            val whole = VideoPicture((frameW * pixelRatio).toInt(), frameH)
            if (codedW == null || codedH == null || codedW <= 0 || codedH <= 0) return whole
            if (codedW > frameW || codedH > frameH || (codedW == frameW && codedH == frameH)) return whole
            val shareX = codedW.toFloat() / frameW
            val shareY = codedH.toFloat() / frameH
            // Same shape, only larger: the decoder scaled the whole picture up.
            if (abs(shareX - shareY) < 0.004f) return whole
            return VideoPicture((codedW * pixelRatio).toInt(), codedH, shareX, shareY)
        }

        /** The picture size in an H.264 track's own header; null for other codecs and rotated videos. */
        fun codedSize(format: Format?): Pair<Int, Int>? {
            if (format == null || format.sampleMimeType != MimeTypes.VIDEO_H264 || format.rotationDegrees != 0) return null
            val data = format.initializationData.firstOrNull() ?: return null
            // Skip the start code (00 00 01 or 00 00 00 01).
            val start = data.indexOfFirst { it.toInt() != 0 } + 1
            if (start !in 3..4 || start >= data.size || data[start - 1].toInt() != 1) return null
            return runCatching { NalUnitUtil.parseSpsNalUnit(data, start, data.size).let { it.width to it.height } }.getOrNull()
        }
    }
}
