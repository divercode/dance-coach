package com.dancecoach.dance_coach

import android.media.MediaCodec
import android.media.MediaCodecList
import android.os.Build
import android.util.Log
import android.media.MediaExtractor
import android.media.MediaFormat
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Callable
import android.os.Process
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * FEAT-04：把视频里的声音解码成单声道、低采样率的 16 位 PCM（小端），交给 Dart 识别节拍。
 *
 * 边解码边混成单声道、边降采样（每个输出样本取对应输入区间的平均，兼做简单的低通），
 * 不把整段原始 PCM 留在内存里。最多解码 [maxSeconds] 秒。
 *
 * 解码器一帧一帧地来回交接（每帧约 23ms 的声音），单线程时大部分时间在等交接，
 * 所以把要解码的时间段切成几段，每段用自己的解码器并行解码，按时间戳写回同一个数组。
 */
object AudioDecoder {
    class NoAudio : Exception("视频里没有声音轨道")
    class Cancelled : Exception("已取消")

    /** 取消正在进行的解码（修订 V7）。 */
    val cancelled = AtomicBoolean(false)

    /**
     * OPT-06 TC-09：视频正在播放。播放时几段按顺序同时只解 [playingParts] 段（前面的段解完，
     * 后面的才接着解），不和界面、播放器抢 CPU；停下后剩下的几段一起解。不管开始时是不是在播放，
     * 段数都一样（OPT-06 M2：以前播放中开始的只切 [playingParts] 段，停下后也不会变快）。
     * 解码线程都是后台优先级。
     */
    val playing = AtomicBoolean(false)

    /** 播放时同时解几段：6 核及以上 2 段，否则 1 段（OPT-06 TC-09）。 */
    val playingParts: Int
        get() = if (Runtime.getRuntime().availableProcessors() >= 6) 2 else 1

    /** 每段从起点往前多解一点再开始写，跳过解码器刚 seek 后的不稳定输出。 */
    private const val PRE_ROLL_US = 200_000L

    /**
     * [onProgress] 在解码线程里调用，参数是 0～100。
     * 正在播放（[playing]）时同时只解 [playingParts] 段，中途可以改（OPT-06 TC-09）。
     */
    fun decode(path: String, outRate: Int, maxSeconds: Int, onProgress: (Int) -> Unit = {}): ByteArray {
        cancelled.set(false)
        val probe = MediaExtractor()
        val durationUs: Long
        val shiftUs: Long
        val mime: String
        try {
            probe.setDataSource(path)
            val track = audioTrack(probe) ?: throw NoAudio()
            val f = probe.getTrackFormat(track)
            durationUs = if (f.containsKey(MediaFormat.KEY_DURATION)) f.getLong(MediaFormat.KEY_DURATION) else -1L
            shiftUs = priming(probe, f)
            mime = f.getString(MediaFormat.KEY_MIME)!!
        } finally {
            probe.release()
        }
        val limitUs = maxSeconds * 1_000_000L
        val totalUs = if (durationUs > 0) minOf(durationUs, limitUs) else limitUs
        val total = (totalUs * outRate / 1_000_000L).toInt()
        val out = ShortArray(total)

        // OPT-06 G7：优先软件解码器；只有软件解码器时才并行（硬件解码器实例有限，不和播放器抢）。
        // 时长不明或很短时也只开一段。
        val swName = softwareDecoderName(mime)
        // 正在播放时也按最多的段数切，同时解几段由 mayRun 控制（OPT-06 M2）。
        val parts = if (swName == null || durationUs <= 0 || totalUs < 30_000_000L) {
            1
        } else {
            Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
        }
        val done = DoubleArray(parts)
        var lastReported = -1
        val report = { i: Int, frac: Double ->
            synchronized(done) {
                done[i] = frac
                val pct = (done.sum() / parts * 100).toInt()
                if (pct >= lastReported + 5) {
                    lastReported = pct
                    onProgress(pct)
                }
            }
        }
        Log.i("DanceCoach", "decodeAudio codec=${swName ?: "hardware"} parts=$parts playing=${playing.get()}")
        var written: Int
        if (parts == 1) {
            written = decodeRange(path, { true }, 0, total, outRate, out, shiftUs, swName) { report(0, it) }
        } else {
            val pool = Executors.newFixedThreadPool(parts) { r ->
                Thread({
                    Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
                    r.run()
                }, "dance-decode-part")
            }
            try {
                val step = total / parts
                val partDone = java.util.concurrent.atomic.AtomicIntegerArray(parts)
                val jobs = (0 until parts).map { i ->
                    val from = i * step
                    val to = if (i == parts - 1) total else (i + 1) * step
                    // 播放时前面没解完的段不到 playingParts 个，这一段才能解。
                    val mayRun = { !playing.get() || (0 until i).count { partDone.get(it) == 0 } < playingParts }
                    pool.submit(Callable {
                        try {
                            decodeRange(path, mayRun, from, to, outRate, out, shiftUs, swName) { report(i, it) }
                        } finally {
                            partDone.set(i, 1)
                        }
                    })
                }
                written = 0
                try {
                    for (j in jobs) written = maxOf(written, j.get())
                } catch (e: java.util.concurrent.ExecutionException) {
                    throw e.cause ?: e
                }
            } finally {
                pool.shutdown()
            }
        }
        // 时长不明时，按实际写到的位置截断。
        val n = if (durationUs <= 0) written else total
        val bytes = ByteBuffer.allocate(n * 2).order(ByteOrder.LITTLE_ENDIAN)
        bytes.asShortBuffer().put(out, 0, n)
        return bytes.array()
    }

    /**
     * 修订 V3：AAC 等编码开头有"前置填充"（encoder delay）。播放器（ExoPlayer）播放时会扣掉，
     * 所以播放器的 0 秒对应解码出来的第 delay 个采样。MediaExtractor 按 edit list 把开头的时间戳
     * 挪成负数时已经扣过了；没挪（第一帧时间戳 ≥ 0）而文件里标了 encoder-delay 时要自己扣。
     * 返回还要自己扣掉的微秒数。
     */
    private fun priming(ex: MediaExtractor, f: MediaFormat): Long {
        val delay = if (f.containsKey("encoder-delay")) f.getInteger("encoder-delay") else 0
        val rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        ex.selectTrack(audioTrack(ex) ?: return 0)
        val first = ex.sampleTime
        val shift = if (delay > 0 && first >= 0) delay * 1_000_000L / rate else 0L
        Log.i("DanceCoach", "decodeAudio priming: encoder-delay=$delay rate=$rate firstPts=${first}us shift=${shift}us")
        return shift
    }

    /** 修订 V8 / OPT-06 G7：找一个能解 [mime] 的软件解码器，没有返回 null（用硬件的）。 */
    private fun softwareDecoderName(mime: String): String? {
        for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
            if (info.isEncoder || info.supportedTypes.none { it.equals(mime, ignoreCase = true) }) continue
            val sw = if (Build.VERSION.SDK_INT >= 29) {
                info.isSoftwareOnly
            } else {
                info.name.startsWith("OMX.google.") || info.name.startsWith("c2.android.")
            }
            if (sw) return info.name
        }
        return null
    }

    private fun audioTrack(ex: MediaExtractor): Int? {
        for (i in 0 until ex.trackCount) {
            if (ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) return i
        }
        return null
    }

    /**
     * 解码输出样本 [from, to) 这一段写进 [out]，返回写到的最大位置 + 1。
     * 输出位置按每个输出缓冲的时间戳算，几段拼起来时间是对的。
     */
    private fun decodeRange(
        path: String,
        mayRun: () -> Boolean,
        from: Int,
        to: Int,
        outRate: Int,
        out: ShortArray,
        shiftUs: Long,
        codecName: String?,
        progress: (Double) -> Unit,
    ): Int {
        // 正在播放、还没轮到这一段：先等着，不占解码器（OPT-06 M2）。
        while (!mayRun() && !cancelled.get()) Thread.sleep(100)
        if (cancelled.get()) throw Cancelled()
        val extractor = MediaExtractor()
        extractor.setDataSource(path)
        val track = audioTrack(extractor) ?: run {
            extractor.release()
            throw NoAudio()
        }
        extractor.selectTrack(track)
        val format = extractor.getTrackFormat(track)
        val startUs = from * 1_000_000L / outRate
        val endUs = to * 1_000_000L / outRate
        if (from > 0) extractor.seekTo(maxOf(0L, startUs + shiftUs - PRE_ROLL_US), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)

        val codec = codecName?.let { runCatching { MediaCodec.createByCodecName(it) }.getOrNull() }
            ?: MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(format, null, null, 0)
        codec.start()

        var inRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var chunk = ShortArray(0)
        // 正在累加的输出样本位置和累加值。
        var cur = -1
        var acc = 0.0
        var accN = 0
        var maxWritten = from

        fun flush() {
            if (cur in from until to && accN > 0) {
                out[cur] = (acc / accN).toInt().coerceIn(-32768, 32767).toShort()
                if (cur + 1 > maxWritten) maxWritten = cur + 1
            }
            acc = 0.0
            accN = 0
        }

        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        try {
            while (!outputDone) {
                if (cancelled.get()) throw Cancelled()
                // 解到一半开始播放了：轮不到的先停下等着（OPT-06 TC-09）。
                while (!mayRun() && !cancelled.get()) Thread.sleep(100)
                // 能喂就一直喂（不等待），输出那边再短暂等一下。
                while (!inputDone) {
                    val ii = codec.dequeueInputBuffer(0)
                    if (ii < 0) break
                    val buf = codec.getInputBuffer(ii)!!
                    val n = extractor.readSampleData(buf, 0)
                    val t = extractor.sampleTime
                    if (n < 0 || t > endUs + shiftUs) {
                        codec.queueInputBuffer(ii, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(ii, 0, n, t, 0)
                        extractor.advance()
                    }
                }
                val oi = codec.dequeueOutputBuffer(info, if (inputDone) 10_000L else 2_000L)
                when {
                    oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val f = codec.outputFormat
                        inRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    }
                    oi >= 0 -> {
                        val buf = codec.getOutputBuffer(oi)!!
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        val shorts = buf.order(ByteOrder.nativeOrder()).asShortBuffer()
                        val n = shorts.remaining()
                        if (chunk.size < n) chunk = ShortArray(n)
                        shorts.get(chunk, 0, n)
                        val frames = n / channels
                        // 这个缓冲第一个样本在输入里的位置（按时间戳）。
                        val base = (info.presentationTimeUs - shiftUs) * inRate / 1_000_000L
                        var p = 0
                        for (fi in 0 until frames) {
                            val o = ((base + fi) * outRate / inRate).toInt()
                            if (o != cur) {
                                flush()
                                cur = o
                            }
                            var s = 0
                            for (c in 0 until channels) s += chunk[p++]
                            acc += s.toDouble() / channels
                            accN++
                        }
                        codec.releaseOutputBuffer(oi, false)
                        if (cur > from) progress(((cur - from).toDouble() / (to - from)).coerceAtMost(1.0))
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0 || cur >= to) outputDone = true
                    }
                }
            }
            flush()
        } finally {
            codec.stop()
            codec.release()
            extractor.release()
        }
        return maxWritten
    }
}
