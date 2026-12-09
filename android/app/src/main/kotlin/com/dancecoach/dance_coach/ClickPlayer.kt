package com.dancecoach.dance_coach

import android.media.AudioAttributes
import android.media.SoundPool
import android.util.Log

/**
 * 节拍器的点击声：直接用系统 SoundPool，启动时把三种声音预先载入，之后每一拍只是一次 play()。
 * 跟视频声音一样走媒体音量，不抢音频焦点（视频声音不会变小）。
 */
class ClickPlayer {
    private var pool: SoundPool? = null
    private val ids = IntArray(3)
    private var loaded = 0

    /** 载入三种声音（重音、次重音、轻音的 wav 路径），全部载好后回调。 */
    fun load(paths: List<String>, onDone: (Boolean) -> Unit) {
        release()
        val p = SoundPool.Builder()
            .setMaxStreams(4)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
            .build()
        pool = p
        loaded = 0
        var failed = false
        var answered = false
        p.setOnLoadCompleteListener { _, _, status ->
            if (status != 0) failed = true
            loaded++
            if (loaded == paths.size && !answered) {
                answered = true
                Log.i(TAG, "click sounds loaded, ok=${!failed}")
                onDone(!failed)
            }
        }
        paths.forEachIndexed { i, path -> ids[i] = p.load(path, 1) }
    }

    fun play(level: Int, volume: Float) {
        val p = pool ?: return
        if (loaded < 3 || level !in 0..2) return
        val v = volume.coerceIn(0f, 1f)
        p.play(ids[level], v, v, 1, 0, 1f)
    }

    fun release() {
        pool?.release()
        pool = null
        loaded = 0
    }

    private companion object {
        const val TAG = "DanceCoach"
    }
}
