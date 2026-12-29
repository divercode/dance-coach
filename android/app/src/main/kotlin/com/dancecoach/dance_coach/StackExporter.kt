@file:OptIn(UnstableApi::class)

package com.dancecoach.dance_coach

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.media.MediaCodecList
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.provider.MediaStore
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.OverlaySettings
import androidx.media3.common.VideoCompositorSettings
import androidx.media3.common.audio.SpeedProvider
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.TextureOverlay
import androidx.media3.effect.ScaleAndRotateTransformation
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

private const val TAG = "DanceCoach"

/** 一次合成要用到的参数，全部由 Dart 端算好传过来。 */
data class StackParams(
    val source: String,
    val sourceStartMs: Long,
    val sourceEndMs: Long,
    val speed: Float,
    val sourceMirror: Boolean,
    val recording: String,
    val recordingStartMs: Long,
    val recordingEndMs: Long,
    val recordingMirror: Boolean,
    /** 整体宽度（1080 或 720）。 */
    val width: Int,
    /** 上下两半各自的高度，不含分隔线。 */
    val half: Int,
    /** 分隔线高度。 */
    val divider: Int,
    /** 在视频里烧录"原视频""我的录像"标签。 */
    val labels: Boolean,
    val sourceLabel: String,
    val recordingLabel: String,
    val out: String,
)

/**
 * 把原视频（上）和录像（下）拼成一个竖着的视频。
 * 用 Media3 Transformer 的多轨合成，走手机硬件编码；声音用原视频的（按练习速度变速、保持音调）。
 */
class StackExporter(private val context: Context, private val handler: Handler) {
    private var transformer: Transformer? = null
    private var progressTask: Runnable? = null

    // Transformer 被取消后不会再回调，要自己通知调用方结束。
    private var pendingCancel: (() -> Unit)? = null

    fun start(
        p: StackParams,
        onProgress: (Int) -> Unit,
        onDone: () -> Unit,
        onError: (String) -> Unit,
    ) {
        cancel()
        File(p.out).delete()
        // 合成一开始就抛出什么（BUG-12：旧手机上 NoClassDefFoundError 是 Error，Flutter 只接
        // RuntimeException，原来整个 App 就没了，录像跟着丢）：都当成合成失败回给页面，进度计时、
        // 没写完的文件收拾干净，再点"重试"能重新开始。
        try {
            startUnsafe(p, onProgress, onDone, onError)
        } catch (e: Throwable) {
            Log.e(TAG, "stack export could not start", e)
            stopProgress()
            val t = transformer
            transformer = null
            pendingCancel = null
            try {
                t?.cancel()
            } catch (_: Throwable) {
            }
            File(p.out).delete()
            onError("START_FAILED: ${e.javaClass.simpleName}: ${describe(e)}")
        }
    }

    private fun startUnsafe(
        p: StackParams,
        onProgress: (Int) -> Unit,
        onDone: () -> Unit,
        onError: (String) -> Unit,
    ) {
        val source = EditedMediaItem.Builder(clip(p.source, p.sourceStartMs, p.sourceEndMs))
            .setEffects(Effects(listOf(), tileEffects(p, top = true)))
            .apply { if (p.speed != 1f) setSpeed(ConstantSpeed(p.speed)) }
            .build()
        val recording = EditedMediaItem.Builder(clip(p.recording, p.recordingStartMs, p.recordingEndMs))
            .setRemoveAudio(true)
            .setEffects(Effects(listOf(), tileEffects(p, top = false)))
            .build()

        val top = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_AUDIO, C.TRACK_TYPE_VIDEO))
            .addItem(source)
            .build()
        val bottom = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_VIDEO))
            .addItem(recording)
            .build()

        val outSize = Size(p.width, p.half * 2 + p.divider)
        val layout = object : VideoCompositorSettings {
            override fun getOutputSize(inputSizes: List<Size>): Size = outSize

            override fun getOverlaySettings(inputId: Int, presentationTimeUs: Long): OverlaySettings =
                if (inputId == 0) {
                    // 原视频贴着上边
                    StaticOverlaySettings.Builder()
                        .setOverlayFrameAnchor(0f, 1f)
                        .setBackgroundFrameAnchor(0f, 1f)
                        .build()
                } else {
                    // 录像贴着下边
                    StaticOverlaySettings.Builder()
                        .setOverlayFrameAnchor(0f, -1f)
                        .setBackgroundFrameAnchor(0f, -1f)
                        .build()
                }
        }

        // HDR 视频（iPhone 默认拍的）先转成普通颜色（BUG-04 1.4）。默认"保留 HDR"时，
        // 手机有 HDR 编码器就会保留，而拼接两路画面的 DefaultVideoCompositor 遇到 HDR 帧
        // 直接报 "HDR input is not supported."（media3-effect 1.11.1）。普通视频不受影响。
        val composition = Composition.Builder(listOf(top, bottom))
            .setVideoCompositorSettings(layout)
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()

        // 每次导出只回一次结果（BUG-04 验收第 5 条）：合成快结束时取消，会先回 CANCELLED，
        // 随后 Transformer 又回一次完成，第二次回复会抛 "Reply already submitted" 让 App 闪退。
        val replied = AtomicBoolean(false)
        fun once(block: () -> Unit) {
            if (replied.compareAndSet(false, true)) block()
        }
        lateinit var self: Transformer
        // 旧的导出晚到的回调不能把新导出的状态清掉。
        fun clearIfCurrent() {
            if (transformer === self) {
                stopProgress()
                transformer = null
                pendingCancel = null
            }
        }

        val t = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    Log.i(TAG, "stack export done: ${p.out}")
                    clearIfCurrent()
                    once { onDone() }
                }

                override fun onError(
                    composition: Composition,
                    exportResult: ExportResult,
                    exportException: ExportException,
                ) {
                    Log.e(TAG, "stack export failed", exportException)
                    clearIfCurrent()
                    once {
                        File(p.out).delete()
                        onError(exportException.errorCodeName + ": " + describe(exportException))
                    }
                }
            })
            .build()
        self = t
        transformer = t
        pendingCancel = { once { File(p.out).delete(); onError("CANCELLED") } }
        Log.i(TAG, "stack export start: $p")
        t.start(composition, p.out)

        val holder = ProgressHolder()
        val task = object : Runnable {
            override fun run() {
                val current = transformer ?: return
                if (current.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
                    onProgress(holder.progress)
                }
                handler.postDelayed(this, 300)
            }
        }
        progressTask = task
        handler.post(task)
    }

    fun cancel() {
        stopProgress()
        val t = transformer ?: return
        transformer = null
        t.cancel()
        pendingCancel?.invoke()
        pendingCancel = null
    }

    /**
     * 错误信息连同 cause 链上的文字一起带回去（BUG-04 验收第 15 条）：真正的原因（例如
     * "HDR input is not supported."）在里层，外层只有一句笼统的话。
     */
    private fun describe(e: Throwable): String =
        generateSequence(e) { it.cause }
            .take(6)
            .mapNotNull { it.message?.takeIf(String::isNotBlank) }
            .distinct()
            .joinToString(" ← ")

    private fun stopProgress() {
        progressTask?.let { handler.removeCallbacks(it) }
        progressTask = null
    }

    private fun clip(path: String, startMs: Long, endMs: Long): MediaItem =
        MediaItem.Builder()
            .setUri(Uri.fromFile(File(path)))
            .setClippingConfiguration(
                MediaItem.ClippingConfiguration.Builder()
                    .setStartPositionMs(startMs)
                    .setEndPositionMs(endMs)
                    .build(),
            )
            .build()

    /**
     * 上半或下半的一整块：视频按原比例完整放进去、居中，空的地方是黑边（和对比页一样）；
     * 再盖一层图：分隔线的一半（上半在底边、下半在顶边）和左上角的标签。
     * 两块上下拼起来正好是整个画面。
     */
    private fun tileEffects(p: StackParams, top: Boolean): List<Effect> {
        val lineTop = p.divider / 2
        val lineBottom = p.divider - lineTop
        val tileHeight = p.half + if (top) lineTop else lineBottom
        val list = mutableListOf<Effect>()
        if (if (top) p.sourceMirror else p.recordingMirror) {
            list += ScaleAndRotateTransformation.Builder().setScale(-1f, 1f).build()
        }
        list += Presentation.createForWidthAndHeight(p.width, tileHeight, Presentation.LAYOUT_SCALE_TO_FIT)
        val bitmap = tileOverlay(
            width = p.width,
            height = tileHeight,
            lineAtTop = !top,
            line = if (top) lineTop else lineBottom,
            label = if (!p.labels) null else if (top) p.sourceLabel else p.recordingLabel,
        )
        list += OverlayEffect(listOf<TextureOverlay>(BitmapOverlay.createStaticBitmapOverlay(bitmap)))
        return list
    }

    /** 和整块一样大的透明图，画分隔线和标签。标签样式按对比页等比例放大。 */
    private fun tileOverlay(width: Int, height: Int, lineAtTop: Boolean, line: Int, label: String?): Bitmap {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        if (line > 0) {
            val paint = Paint().apply { color = 0xFF3A3A3A.toInt() }
            val y = if (lineAtTop) 0f else (height - line).toFloat()
            canvas.drawRect(0f, y, width.toFloat(), y + line, paint)
        }
        if (label != null) {
            // 对比页在 400dp 左右宽的屏上：字 13、左右内边距 10、上下 4，离边 10 / 8。
            val s = width / 400f
            val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.WHITE
                textSize = 13f * s
            }
            val fm = text.fontMetrics
            val textW = text.measureText(label)
            val textH = fm.descent - fm.ascent
            val left = 10f * s
            val topY = (if (lineAtTop) line.toFloat() else 0f) + 8f * s
            val rect = RectF(left, topY, left + textW + 20f * s, topY + textH + 8f * s)
            val bg = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(140, 0, 0, 0) }
            canvas.drawRoundRect(rect, rect.height() / 2, rect.height() / 2, bg)
            canvas.drawText(label, left + 10f * s, topY + 4f * s - fm.ascent, text)
        }
        return bitmap
    }

    /** 整段同一个速度。 */
    private class ConstantSpeed(private val speed: Float) : SpeedProvider {
        override fun getSpeed(timeUs: Long): Float = speed
        override fun getNextSpeedChangeTimeUs(timeUs: Long): Long = C.TIME_UNSET
    }

    companion object {
        /** 手机有没有能编码这个尺寸的 H.264 编码器（竖着或横着都算，Transformer 会自己转）。 */
        fun canEncode(width: Int, height: Int): Boolean = try {
            MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.any { info ->
                info.isEncoder &&
                    info.supportedTypes.any { it.equals(MimeTypes.VIDEO_H264, ignoreCase = true) } &&
                    info.getCapabilitiesForType(MimeTypes.VIDEO_H264).videoCapabilities?.let {
                        it.isSizeSupported(width, height) || it.isSizeSupported(height, width)
                    } == true
            }
        } catch (e: Exception) {
            Log.w(TAG, "canEncode failed", e)
            true
        }

        /**
         * 复制到系统相册（Movies/舞蹈跟练），返回给用户看的位置。
         * 在后台线程调用。
         */
        fun saveToGallery(context: Context, path: String, name: String): String {
            val src = File(path)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val resolver = context.contentResolver
                val values = ContentValues().apply {
                    put(MediaStore.Video.Media.DISPLAY_NAME, name)
                    put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                    put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/舞蹈跟练")
                    put(MediaStore.Video.Media.IS_PENDING, 1)
                }
                val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                    ?: throw IllegalStateException("相册不让写入")
                try {
                    resolver.openOutputStream(uri).use { out ->
                        requireNotNull(out) { "打不开相册文件" }
                        src.inputStream().use { it.copyTo(out) }
                    }
                    values.clear()
                    values.put(MediaStore.Video.Media.IS_PENDING, 0)
                    resolver.update(uri, values, null, null)
                } catch (e: Exception) {
                    resolver.delete(uri, null, null)
                    throw e
                }
                return "相册里的 Movies/舞蹈跟练/$name"
            }
            // Android 9 及以下：放在 App 自己的公开目录里，再通知相册扫描。
            val dir = File(context.getExternalFilesDir(Environment.DIRECTORY_MOVIES), "舞蹈跟练")
            dir.mkdirs()
            val dst = File(dir, name)
            try {
                src.copyTo(dst, overwrite = true)
            } catch (e: Exception) {
                // 空间满了等原因没拷完：相册里不留半截的（BUG-11 2.3）。
                dst.delete()
                throw e
            }
            MediaScannerConnection.scanFile(context, arrayOf(dst.path), arrayOf("video/mp4"), null)
            return dst.path
        }
    }
}
