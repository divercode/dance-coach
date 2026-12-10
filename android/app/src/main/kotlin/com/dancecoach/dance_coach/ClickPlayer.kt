package com.dancecoach.dance_coach

import android.content.Context
import android.content.pm.ApplicationInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTimestamp
import android.media.AudioTrack
import android.media.SoundPool
import android.os.Build
import android.os.Handler
import android.util.Log
import java.io.File
import java.util.concurrent.LinkedBlockingQueue

/**
 * 节拍器的点击声（BUG-02）。两种发声方式：
 *
 * - **pool**：系统 SoundPool。三种声音预先载入，每一拍只是一次 play()。
 * - **track**：自己开一个常驻的 AudioTrack，后台线程不停写数据，点击时把声音混进去。
 *   不依赖 SoundPool，在 SoundPool 载不进或放不出声的手机上兜底。
 *
 * 两种方式都走媒体音量、不抢音频焦点（视频声音不会变小）。
 * 以前 SoundPool 载入失败时不会回调、play() 失败也不检查，节拍器就"静默不响"。
 * 现在载入有超时，每一步的结果都写日志，并通过返回值告诉 Dart 端。
 */
class ClickPlayer(private val context: Context, private val main: Handler) {
    private val debug = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0

    private var engine: String? = null
    private var generation = 0

    // ---- pool
    private var pool: SoundPool? = null
    private var poolIds = IntArray(0)
    private var lastStream = 0

    // ---- track
    private var track: AudioTrack? = null
    private var writer: Thread? = null
    @Volatile private var running = false

    /** 兼容方式是否在出声（OPT-02 3.3）：不响时暂停 AudioTrack，写入线程等着不空转。 */
    @Volatile private var active = false
    private val lock = Object()
    private var clips: Array<ShortArray> = emptyArray()
    private val queue = LinkedBlockingQueue<Triple<Int, Float, Boolean>>()
    private var count = 0

    /**
     * 兼容方式的 AudioTrack 量出来的输出延迟（毫秒，OPT-08 2.5）：用 getTimestamp 推算"已写入帧数 −
     * 已播出帧数"。没用兼容方式、还没出过声或量不出来时为 null。换输出设备时清掉重新量。
     */
    @Volatile var trackLatencyMs: Int? = null

    fun resetLatency() {
        trackLatencyMs = null
    }

    private val attributes: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    /**
     * 载入一组声音（44.1kHz 单声道 16 位 WAV 数据）：Dart 端约定前 3 个是嗒嗒声的
     * 重音、次重音、轻音，后面是报数（FEAT-02）。[mode] 是 "pool" 或 "track"。
     * 结果通过 [onDone] 返回：ok、engine、detail（失败原因）。
     */
    fun load(wavs: List<ByteArray>, mode: String, onDone: (Map<String, Any?>) -> Unit) {
        release()
        val gen = ++generation
        if (wavs.isEmpty()) {
            onDone(result(false, mode, "没有声音数据"))
            return
        }
        count = wavs.size
        if (simulatedFailure()) {
            Log.w(TAG, "click sounds load failed (simulated), engine=$mode")
            onDone(result(false, mode, "模拟载入失败"))
            return
        }
        try {
            when (mode) {
                "track" -> {
                    startTrack(wavs)
                    engine = "track"
                    Log.i(TAG, "click sounds loaded, engine=track ok=true")
                    onDone(result(true, "track", null))
                }
                else -> loadPool(wavs, gen, onDone)
            }
        } catch (e: Throwable) {
            Log.e(TAG, "click sounds load failed, engine=$mode", e)
            release()
            onDone(result(false, mode, e.message ?: e.toString()))
        }
    }

    /**
     * 放第 [level] 个声音。[cut] 为 true 时先停掉上一声（报数时拍子太密，
     * 前一个字还没念完就念下一个，FEAT-02 3.5）。返回 false 表示系统没接受这次播放。
     */
    fun play(level: Int, volume: Float, cut: Boolean = false): Boolean {
        if (level !in 0 until count) return false
        val v = volume.coerceIn(0f, 1f)
        val ok = when (engine) {
            "pool" -> {
                val p = pool
                if (cut && lastStream != 0) p?.stop(lastStream)
                val stream = p?.play(poolIds[level], v, v, 1, 0, 1f) ?: 0
                if (stream == 0) Log.w(TAG, "click play failed, engine=pool level=$level streamId=0")
                lastStream = stream
                stream != 0
            }
            "track" -> {
                // 还停着就先恢复，保证第一拍不丢（OPT-02 3.3）。
                if (!active) setActive(true, auto = true)
                val t = track
                val alive = running && t != null && t.playState == AudioTrack.PLAYSTATE_PLAYING
                if (alive) queue.offer(Triple(level, v, cut))
                else Log.w(TAG, "click play failed, engine=track running=$running state=${t?.playState}")
                alive
            }
            else -> {
                Log.w(TAG, "click play ignored: no sounds loaded")
                false
            }
        }
        if (debug && ok) Log.d(TAG, "click play engine=$engine level=$level volume=$v")
        return ok
    }

    /**
     * 节拍器要不要出声（OPT-02 3.3）。只影响兼容方式：不出声时暂停 AudioTrack、清掉缓冲，
     * 写入线程停下等待；出声时恢复。SoundPool 空闲时本来就不占输出，不用管。
     */
    fun setActive(on: Boolean, auto: Boolean = false) {
        synchronized(lock) {
            if (on == active) return
            active = on
            val t = track
            if (engine != "track" || t == null) return
            try {
                if (on) {
                    t.play()
                    lock.notifyAll()
                } else {
                    t.pause()
                    t.flush()
                }
                Log.i(TAG, "click track ${if (on) "resumed" else "paused"}${if (auto) " (auto, on play)" else ""}")
            } catch (e: IllegalStateException) {
                Log.w(TAG, "click track setActive($on) failed", e)
            }
        }
    }

    fun release() {
        generation++
        engine = null
        lastStream = 0
        pool?.release()
        pool = null
        running = false
        writer?.interrupt()
        writer = null
        track?.let {
            try { it.stop() } catch (_: Throwable) {}
            it.release()
        }
        track = null
        queue.clear()
    }

    // ------------------------------------------------------------ SoundPool

    private fun loadPool(wavs: List<ByteArray>, gen: Int, onDone: (Map<String, Any?>) -> Unit) {
        val dir = File(context.cacheDir, "metronome").apply { mkdirs() }
        val p = SoundPool.Builder().setMaxStreams(4).setAudioAttributes(attributes).build()
        pool = p
        poolIds = IntArray(wavs.size)
        val statuses = IntArray(wavs.size) { Int.MIN_VALUE }
        var answered = false

        fun finish(ok: Boolean, detail: String?) {
            if (answered || gen != generation) return
            answered = true
            Log.i(TAG, "click sounds loaded, engine=pool ok=$ok statuses=${statuses.joinToString()} ${detail ?: ""}")
            if (ok) engine = "pool" else { pool?.release(); pool = null }
            onDone(result(ok, "pool", detail))
        }

        p.setOnLoadCompleteListener { _, sampleId, status ->
            val i = poolIds.indexOf(sampleId)
            if (i >= 0) statuses[i] = status
            if (status != 0) finish(false, "第 ${i + 1} 个声音载入失败（status=$status）")
            else if (statuses.all { it == 0 }) finish(true, null)
        }
        for (i in wavs.indices) {
            val f = File(dir, "click_$i.wav")
            f.writeBytes(wavs[i])
            val id = p.load(f.path, 1)
            // load() 打不开文件时返回 0，而且不会再回调。
            if (id == 0) {
                finish(false, "第 ${i + 1} 个声音打不开")
                return
            }
            poolIds[i] = id
        }
        // 个别手机载入回调一直不来，等太久就当失败，好让 Dart 端换方式。
        main.postDelayed({ finish(false, "载入超时") }, 2500)
    }

    // ------------------------------------------------------------ AudioTrack

    private fun startTrack(wavs: List<ByteArray>) {
        clips = Array(wavs.size) { pcmOf(wavs[it]) }
        val rate = SAMPLE_RATE
        val chunk = rate / 100 // 每次写 10 毫秒
        val minBuf = AudioTrack.getMinBufferSize(
            rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT,
        )
        val bufBytes = maxOf(minBuf, chunk * 2 * 4)
        val t = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val b = AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(rate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                .setBufferSizeInBytes(bufBytes)
                .setTransferMode(AudioTrack.MODE_STREAM)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                b.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            }
            b.build()
        } else {
            @Suppress("DEPRECATION")
            AudioTrack(
                AudioManager.STREAM_MUSIC, rate, AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT, bufBytes, AudioTrack.MODE_STREAM,
            )
        }
        if (t.state != AudioTrack.STATE_INITIALIZED) {
            t.release()
            throw IllegalStateException("AudioTrack 初始化失败（state=${t.state}）")
        }
        // 先不播放：节拍器要响时 Dart 端发 clickActive，或者第一次发声时自动恢复（OPT-02 3.3）。
        active = false
        track = t
        running = true
        val local = clips
        writer = Thread({ writeLoop(t, local, chunk) }, "dance-click").apply {
            priority = Thread.MAX_PRIORITY
            start()
        }
    }

    /**
     * 出声期间每 10 毫秒写一块数据：没有点击时写静音，有点击时把声音混进去，延迟稳定。
     * 不出声（[active] 为 false）时停在这里等，不占 CPU、不写数据。
     */
    private fun writeLoop(t: AudioTrack, clips: Array<ShortArray>, chunk: Int) {
        val out = ShortArray(chunk)
        val mix = FloatArray(chunk)
        // 正在响的声音：（第几种，已经放到第几个采样，音量，剩余淡出采样数；−1 表示不淡出）
        val voices = ArrayList<FloatArray>()
        val fade = SAMPLE_RATE / 200 // 截断时 5 毫秒淡出，避免爆音
        var written = 0L
        var writes = 0
        val stamp = AudioTimestamp()
        try {
            while (running) {
                synchronized(lock) {
                    if (!active) {
                        while (running && !active) lock.wait()
                        voices.clear() // 暂停前没放完的声音不要接着放
                        written = 0L // 暂停时清了缓冲，写入帧数从头算
                        writes = 0
                    }
                }
                while (true) {
                    val (level, v, cut) = queue.poll() ?: break
                    if (cut) for (old in voices) if (old[3] < 0) old[3] = fade.toFloat()
                    voices.add(floatArrayOf(level.toFloat(), 0f, v, -1f))
                }
                java.util.Arrays.fill(mix, 0f)
                val it = voices.iterator()
                while (it.hasNext()) {
                    val voice = it.next()
                    val clip = clips[voice[0].toInt()]
                    var pos = voice[1].toInt()
                    val gain = voice[2]
                    var left = voice[3].toInt()
                    var i = 0
                    while (i < chunk && pos < clip.size && left != 0) {
                        val g = if (left > 0) gain * left-- / fade else gain
                        mix[i] += clip[pos] * g
                        i++
                        pos++
                    }
                    voice[3] = left.toFloat()
                    if (pos >= clip.size || left == 0) it.remove() else voice[1] = pos.toFloat()
                }
                for (i in 0 until chunk) {
                    out[i] = mix[i].coerceIn(-32768f, 32767f).toInt().toShort()
                }
                val n = t.write(out, 0, chunk)
                if (n < 0) {
                    Log.w(TAG, "click track write failed: $n")
                    running = false
                } else {
                    written += n
                    // 每 0.5 秒量一次（OPT-08 2.5）；恢复出声后头一秒不量，时间戳还没稳定。
                    if (++writes % 50 == 0 && writes >= 100) measureLatency(t, stamp, written)
                }
            }
        } catch (_: InterruptedException) {
        } catch (e: Throwable) {
            Log.e(TAG, "click track writer crashed", e)
            running = false
        }
    }

    /**
     * 刚写进去的那一帧什么时候播出来（OPT-08 2.5）：时间戳说 nanoTime 时正在播第 framePosition 帧，
     * 写到第 [written] 帧，所以它在 nanoTime + (written − framePosition) / 采样率 播出，减去现在。
     * 暂停时 flush 后有的系统播出帧数不从 0 算，算出来不在 1～800ms 的丢掉。
     */
    private fun measureLatency(t: AudioTrack, stamp: AudioTimestamp, written: Long) {
        try {
            if (!t.getTimestamp(stamp)) return
            val now = System.nanoTime()
            val ms = (written - stamp.framePosition) * 1000.0 / SAMPLE_RATE -
                (now - stamp.nanoTime) / 1e6
            if (ms in 1.0..800.0) {
                val v = Math.round(ms).toInt()
                if (trackLatencyMs == null) Log.i(TAG, "track output latency ${v}ms")
                trackLatencyMs = v
            }
        } catch (e: Throwable) {
            Log.w(TAG, "track getTimestamp failed", e)
        }
    }

    // ------------------------------------------------------------ 工具

    /**
     * 测试用（只在调试版生效）：App 私有目录里有 `click_fail` 文件时载入直接失败。
     * 文件内容是 `once` 时只失败一次（随后删掉文件），用来测"失败后自动重试"。
     * 创建：`adb shell run-as com.dancecoach.dance_coach sh -c 'echo once > files/click_fail'`
     */
    private fun simulatedFailure(): Boolean {
        if (!debug) return false
        val f = File(context.filesDir, "click_fail")
        if (!f.exists()) return false
        if (f.readText().trim() == "once") f.delete()
        return true
    }

    private fun result(ok: Boolean, engine: String, detail: String?) =
        mapOf("ok" to ok, "engine" to engine, "detail" to detail)

    private companion object {
        const val TAG = "DanceCoach"
        const val SAMPLE_RATE = 44100

        /** 取出 WAV 里的 16 位单声道采样（Dart 端生成的固定格式，44 字节文件头）。 */
        fun pcmOf(wav: ByteArray): ShortArray {
            val n = (wav.size - 44) / 2
            require(n > 0) { "声音数据是空的" }
            return ShortArray(n) {
                val lo = wav[44 + it * 2].toInt() and 0xff
                val hi = wav[45 + it * 2].toInt()
                ((hi shl 8) or lo).toShort()
            }
        }
    }
}
