package com.dancecoach.dance_coach

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Callable
import java.util.concurrent.Executors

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

    /** 每段从起点往前多解一点再开始写，跳过解码器刚 seek 后的不稳定输出。 */
    private const val PRE_ROLL_US = 200_000L

    fun decode(path: String, outRate: Int, maxSeconds: Int): ByteArray {
        val probe = MediaExtractor()
        val durationUs: Long
        try {
            probe.setDataSource(path)
            val track = audioTrack(probe) ?: throw NoAudio()
            val f = probe.getTrackFormat(track)
            durationUs = if (f.containsKey(MediaFormat.KEY_DURATION)) f.getLong(MediaFormat.KEY_DURATION) else -1L
        } finally {
            probe.release()
        }
        val limitUs = maxSeconds * 1_000_000L
        val totalUs = if (durationUs > 0) minOf(durationUs, limitUs) else limitUs
        val total = (totalUs * outRate / 1_000_000L).toInt()
        val out = ShortArray(total)

        // 时长不明或很短时就一段。
        val parts = if (durationUs <= 0 || totalUs < 30_000_000L) {
            1
        } else {
            Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
        }
        var written: Int
        if (parts == 1) {
            written = decodeRange(path, 0, total, outRate, out)
        } else {
            val pool = Executors.newFixedThreadPool(parts)
            try {
                val step = total / parts
                val jobs = (0 until parts).map { i ->
                    val from = i * step
                    val to = if (i == parts - 1) total else (i + 1) * step
                    pool.submit(Callable { decodeRange(path, from, to, outRate, out) })
                }
                written = 0
                for (j in jobs) written = maxOf(written, j.get())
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
    private fun decodeRange(path: String, from: Int, to: Int, outRate: Int, out: ShortArray): Int {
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
        if (from > 0) extractor.seekTo(maxOf(0L, startUs - PRE_ROLL_US), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)

        val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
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
                // 能喂就一直喂（不等待），输出那边再短暂等一下。
                while (!inputDone) {
                    val ii = codec.dequeueInputBuffer(0)
                    if (ii < 0) break
                    val buf = codec.getInputBuffer(ii)!!
                    val n = extractor.readSampleData(buf, 0)
                    val t = extractor.sampleTime
                    if (n < 0 || t > endUs) {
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
                        val base = info.presentationTimeUs * inRate / 1_000_000L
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
