package com.dancecoach.dance_coach

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.util.Log
import java.io.ByteArrayOutputStream

/**
 * 自动校准声音提前量时录音（FEAT-05）。只录在内存里，交给 Dart 端分析完就丢掉，不保存、不上传。
 *
 * 用 `VOICE_RECOGNITION` 来源（系统尽量不加处理），再把降噪、自动增益、回声消除都关掉：
 * 回声消除会把手机自己放的声音从录音里减掉，正好是我们要录的。
 */
class MicRecorder {
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    private val effects = ArrayList<AudioEffect>()
    @Volatile private var running = false
    private val out = ByteArrayOutputStream()
    private var rate = SAMPLE_RATE

    /** 开始录音。调用前要有录音权限。失败时抛异常。 */
    @SuppressLint("MissingPermission")
    fun start() {
        stop()
        out.reset()
        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) throw IllegalStateException("不支持的录音格式（$minBuf）")
        val r = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
            maxOf(minBuf, SAMPLE_RATE / 5 * 2),
        )
        if (r.state != AudioRecord.STATE_INITIALIZED) {
            r.release()
            throw IllegalStateException("录音初始化失败")
        }
        disableEffects(r.audioSessionId)
        rate = r.sampleRate
        r.startRecording()
        if (r.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            r.release()
            releaseEffects()
            throw IllegalStateException("录音开始失败（可能被别的应用占用）")
        }
        record = r
        running = true
        val buf = ByteArray(minBuf)
        thread = Thread({
            while (running) {
                val n = r.read(buf, 0, buf.size)
                if (n > 0) synchronized(out) { out.write(buf, 0, n) }
                else if (n < 0) {
                    Log.w(TAG, "mic read failed: $n")
                    break
                }
            }
        }, "dance-mic").apply { start() }
        Log.i(TAG, "mic calibrate recording started, rate=$rate")
    }

    /** 停下，返回录到的 16 位单声道 PCM 和采样率。 */
    fun stop(): Map<String, Any?> {
        running = false
        thread?.join(500)
        thread = null
        record?.let {
            try { it.stop() } catch (_: Throwable) {}
            it.release()
        }
        record = null
        releaseEffects()
        val bytes = synchronized(out) { out.toByteArray() }
        out.reset()
        return mapOf("rate" to rate, "pcm" to bytes)
    }

    private fun disableEffects(session: Int) {
        try {
            if (NoiseSuppressor.isAvailable()) NoiseSuppressor.create(session)?.let { effects.add(it) }
            if (AutomaticGainControl.isAvailable()) AutomaticGainControl.create(session)?.let { effects.add(it) }
            if (AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(session)?.let { effects.add(it) }
            for (e in effects) e.enabled = false
        } catch (e: Throwable) {
            Log.w(TAG, "mic effects", e)
        }
    }

    private fun releaseEffects() {
        for (e in effects) try { e.release() } catch (_: Throwable) {}
        effects.clear()
    }

    private companion object {
        const val TAG = "DanceCoach"
        const val SAMPLE_RATE = 44100
    }
}
