@file:OptIn(UnstableApi::class)

package com.dancecoach.dance_coach

import android.content.ContentValues
import android.content.Context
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
import androidx.media3.effect.Presentation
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
    val width: Int,
    val topHeight: Int,
    val bottomHeight: Int,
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

        val source = EditedMediaItem.Builder(clip(p.source, p.sourceStartMs, p.sourceEndMs))
            .setEffects(Effects(listOf(), videoEffects(p.sourceMirror, p.width, p.topHeight)))
            .apply { if (p.speed != 1f) setSpeed(ConstantSpeed(p.speed)) }
            .build()
        val recording = EditedMediaItem.Builder(clip(p.recording, p.recordingStartMs, p.recordingEndMs))
            .setRemoveAudio(true)
            .setEffects(Effects(listOf(), videoEffects(p.recordingMirror, p.width, p.bottomHeight)))
            .build()

        val top = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_AUDIO, C.TRACK_TYPE_VIDEO))
            .addItem(source)
            .build()
        val bottom = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_VIDEO))
            .addItem(recording)
            .build()

        val outSize = Size(p.width, p.topHeight + p.bottomHeight)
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

        val composition = Composition.Builder(listOf(top, bottom))
            .setVideoCompositorSettings(layout)
            .build()

        val t = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    Log.i(TAG, "stack export done: ${p.out}")
                    stopProgress()
                    transformer = null
                    pendingCancel = null
                    onDone()
                }

                override fun onError(
                    composition: Composition,
                    exportResult: ExportResult,
                    exportException: ExportException,
                ) {
                    Log.e(TAG, "stack export failed", exportException)
                    stopProgress()
                    transformer = null
                    pendingCancel = null
                    File(p.out).delete()
                    onError(exportException.errorCodeName + ": " + (exportException.message ?: ""))
                }
            })
            .build()
        transformer = t
        pendingCancel = { File(p.out).delete(); onError("CANCELLED") }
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

    private fun videoEffects(mirror: Boolean, width: Int, height: Int): List<Effect> {
        val list = mutableListOf<Effect>()
        if (mirror) list += ScaleAndRotateTransformation.Builder().setScale(-1f, 1f).build()
        list += Presentation.createForWidthAndHeight(width, height, Presentation.LAYOUT_SCALE_TO_FIT)
        return list
    }

    /** 整段同一个速度。 */
    private class ConstantSpeed(private val speed: Float) : SpeedProvider {
        override fun getSpeed(timeUs: Long): Float = speed
        override fun getNextSpeedChangeTimeUs(timeUs: Long): Long = C.TIME_UNSET
    }

    companion object {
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
            src.copyTo(dst, overwrite = true)
            MediaScannerConnection.scanFile(context, arrayOf(dst.path), arrayOf("video/mp4"), null)
            return dst.path
        }
    }
}
