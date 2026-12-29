package com.dancecoach.dance_coach

import android.Manifest
import android.content.Intent
import android.media.AudioAttributes
import android.content.pm.PackageManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer

private const val TAG = "DanceCoach"
private const val REQ_MIC = 7305

class MainActivity : FlutterActivity() {
    // 录像不要声音：摄像头插件不管 enableAudio，只要查到有麦克风权限就会开麦克风（录像里多一条
    // 没声音的音轨，手机亮麦克风的绿点），这里让它查不到。插件查权限走
    // ContextCompat.checkSelfPermission(activity, …)，最后落到这个方法。自动校准自己用的是
    // checkSelfPermission，不受影响（产品经理在安卓 16 模拟器上试过）。
    override fun checkPermission(permission: String, pid: Int, uid: Int): Int =
        if (permission == Manifest.permission.RECORD_AUDIO) {
            PackageManager.PERMISSION_DENIED
        } else {
            super.checkPermission(permission, pid, uid)
        }

    private fun appInfo(): Map<String, Any?> {
        val info = try {
            if (Build.VERSION.SDK_INT >= 33) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, 0)
            }
        } catch (e: Exception) {
            null
        }
        val code = info?.let {
            if (Build.VERSION.SDK_INT >= 28) it.longVersionCode
            else @Suppress("DEPRECATION") it.versionCode.toLong()
        }
        return mapOf(
            "versionName" to info?.versionName,
            "versionCode" to code,
            "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "android" to Build.VERSION.RELEASE,
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private val exporter by lazy { StackExporter(applicationContext, mainHandler) }
    private val clicks by lazy { ClickPlayer(applicationContext, mainHandler) }

    override fun onDestroy() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            (getSystemService(AUDIO_SERVICE) as AudioManager).unregisterAudioDeviceCallback(deviceCallback)
        }
        clicks.release()
        mic.stop()
        super.onDestroy()
    }

    // ------------------------------------------------------------ 录音权限（FEAT-05）

    private val mic by lazy { MicRecorder(applicationContext) }
    private var pendingMic: MethodChannel.Result? = null

    /** 有录音权限返回 "granted"；没有就申请，用户拒绝返回 "denied"，选了"不再询问"返回 "blocked"。 */
    private fun requestMic(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success("granted")
            return
        }
        pendingMic?.success("denied")
        pendingMic = result
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_MIC)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_MIC) return
        val r = pendingMic ?: return
        pendingMic = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        r.success(
            when {
                granted -> "granted"
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                    !shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) -> "blocked"
                else -> "denied"
            },
        )
    }

    // ------------------------------------------------------------ 遥控器（FEAT-08）

    private val remoteKeys by lazy { RemoteKeys(applicationContext) }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean = remoteKeys.onKey(event) || super.dispatchKeyEvent(event)

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) remoteKeys.takeFocus(this)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        remoteKeys.detach()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // 冷启动时收到的分享文字，等 Dart 端准备好后来取。
    private var pendingShare: String? = null

    // 被系统回收后重开（或从最近任务重开）时，intent 还是当初那次分享的，不能再解析一遍（BUG-05 1.1）。
    private var restored = false

    override fun onCreate(savedInstanceState: Bundle?) {
        restored = savedInstanceState != null
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        remoteKeys.attach(flutterEngine.dartExecutor.binaryMessenger)
        pendingShare = if (restored) null else sharedText(intent)
        clearShare(intent)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dance_coach/native")
        channel = ch
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            (getSystemService(AUDIO_SERVICE) as AudioManager).registerAudioDeviceCallback(deviceCallback, mainHandler)
        }
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "takeSharedText" -> {
                    result.success(pendingShare)
                    pendingShare = null
                }
                "mux" -> {
                    val video = call.argument<String>("video")
                    val audio = call.argument<String>("audio")
                    val out = call.argument<String>("out")
                    if (video == null || audio == null || out == null) {
                        result.error("ARGS", "缺少参数", null)
                        return@setMethodCallHandler
                    }
                    Log.i(TAG, "mux start: $out")
                    Thread({
                        val started = System.currentTimeMillis()
                        try {
                            mux(video, audio, out)
                            Log.i(TAG, "mux done in ${System.currentTimeMillis() - started} ms")
                            mainHandler.post { result.success(null) }
                        } catch (e: Throwable) {
                            Log.e(TAG, "mux failed", e)
                            // 只删写到一半的 .part；正式文件可能是以前下好的那份，不能删（BUG-05 1.3）。
                            File("$out.part").delete()
                            mainHandler.post { result.error("MUX", e.message ?: e.toString(), null) }
                        }
                    }, "dance-mux").start()
                }
                "stackExport" -> {
                    val p = try {
                        StackParams(
                            source = call.argument<String>("source")!!,
                            sourceStartMs = call.argument<Number>("sourceStartMs")!!.toLong(),
                            sourceEndMs = call.argument<Number>("sourceEndMs")!!.toLong(),
                            speed = call.argument<Number>("speed")!!.toFloat(),
                            sourceMirror = call.argument<Boolean>("sourceMirror")!!,
                            recording = call.argument<String>("recording")!!,
                            recordingStartMs = call.argument<Number>("recordingStartMs")!!.toLong(),
                            recordingEndMs = call.argument<Number>("recordingEndMs")!!.toLong(),
                            recordingMirror = call.argument<Boolean>("recordingMirror")!!,
                            width = call.argument<Number>("width")!!.toInt(),
                            half = call.argument<Number>("half")!!.toInt(),
                            divider = call.argument<Number>("divider")!!.toInt(),
                            labels = call.argument<Boolean>("labels") ?: true,
                            sourceLabel = call.argument<String>("sourceLabel") ?: "原视频",
                            recordingLabel = call.argument<String>("recordingLabel") ?: "我的录像",
                            out = call.argument<String>("out")!!,
                        )
                    } catch (e: Exception) {
                        result.error("ARGS", "缺少参数：$e", null)
                        return@setMethodCallHandler
                    }
                    // 每次只回一次；StackExporter 自己也接住了所有异常，这里再兜一层（BUG-12）。
                    val replied = java.util.concurrent.atomic.AtomicBoolean(false)
                    try {
                        exporter.start(
                            p,
                            onProgress = { channel?.invokeMethod("stackProgress", it) },
                            onDone = { if (replied.compareAndSet(false, true)) result.success(null) },
                            onError = {
                                if (replied.compareAndSet(false, true)) result.error("EXPORT", it, null)
                            },
                        )
                    } catch (e: Throwable) {
                        Log.e(TAG, "stackExport failed", e)
                        if (replied.compareAndSet(false, true)) {
                            result.error("EXPORT", "START_FAILED: ${e.javaClass.simpleName}: ${e.message}", null)
                        }
                    }
                }
                "micPermission" -> requestMic(result)
                "micStart" -> {
                    try {
                        mic.start()
                        result.success(null)
                    } catch (e: Throwable) {
                        Log.e(TAG, "mic start failed", e)
                        mic.stop()
                        result.error("MIC", e.message ?: e.toString(), null)
                    }
                }
                "micStop" -> result.success(mic.stop())
                "audioOutput" -> result.success(audioOutput())
                "outputLatency" -> result.success(outputLatencies())
                // OPT-13：版本号（安装包的 versionName / versionCode，分架构的包已经加了 2000，
                // 照系统报的给）、手机型号、安卓版本。
                "appInfo" -> result.success(appInfo())
                // BUG-11 2.2：App 自己的目录所在的分区还剩多少字节（availableBytes，不用
                // freeBytes / getAllocatableBytes；FEAT-09 导入时也用它）。
                "freeBytes" -> result.success(
                    try {
                        android.os.StatFs(filesDir.path).availableBytes
                    } catch (e: Exception) {
                        null
                    },
                )
                "canEncode" -> {
                    val w = call.argument<Number>("width")?.toInt() ?: 1080
                    val h = call.argument<Number>("height")?.toInt() ?: 1920
                    result.success(StackExporter.canEncode(w, h))
                }
                "clickLoad" -> {
                    // BUG-02：Dart 端直接传声音数据和发声方式，结果里带上失败原因。
                    val wavs = call.argument<List<ByteArray>>("wavs")
                    if (wavs.isNullOrEmpty()) {
                        result.error("ARGS", "缺少参数", null)
                        return@setMethodCallHandler
                    }
                    val mode = call.argument<String>("mode") ?: "pool"
                    clicks.load(wavs, mode) { r -> mainHandler.post { result.success(r) } }
                }
                "clickPlay" -> {
                    result.success(
                        clicks.play(
                            call.argument<Number>("level")?.toInt() ?: 2,
                            call.argument<Number>("volume")?.toFloat() ?: 1f,
                            call.argument<Boolean>("cut") ?: false,
                        ),
                    )
                }
                "clickActive" -> {
                    clicks.setActive(call.argument<Boolean>("active") ?: false)
                    result.success(null)
                }
                "clickRelease" -> {
                    clicks.release()
                    result.success(null)
                }
                "stackCancel" -> {
                    exporter.cancel()
                    result.success(null)
                }
                "saveToGallery" -> {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    if (path == null || name == null) {
                        result.error("ARGS", "缺少参数", null)
                        return@setMethodCallHandler
                    }
                    Thread({
                        try {
                            val where = StackExporter.saveToGallery(applicationContext, path, name)
                            mainHandler.post { result.success(where) }
                        } catch (e: Throwable) {
                            Log.e(TAG, "saveToGallery failed", e)
                            mainHandler.post { result.error("SAVE", e.message ?: e.toString(), null) }
                        }
                    }, "dance-save").start()
                }
                "decodeAudio" -> {
                    // FEAT-04：视频声音 → 单声道低采样率 16 位 PCM，给 Dart 识别节拍。
                    val path = call.argument<String>("path")
                    val rate = call.argument<Number>("rate")?.toInt() ?: 11025
                    val maxSeconds = call.argument<Number>("maxSeconds")?.toInt() ?: 300
                    if (path == null) {
                        result.error("ARGS", "缺少参数", null)
                        return@setMethodCallHandler
                    }
                    Thread({
                        // OPT-06 TC-09：后台优先级，不和界面、播放器抢 CPU。
                        Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
                        val started = System.currentTimeMillis()
                        try {
                            val pcm = AudioDecoder.decode(path, rate, maxSeconds) { pct ->
                                mainHandler.post { channel?.invokeMethod("decodeProgress", pct) }
                            }
                            Log.i(TAG, "decodeAudio ${pcm.size / 2} samples in ${System.currentTimeMillis() - started} ms")
                            mainHandler.post { result.success(pcm) }
                        } catch (e: AudioDecoder.NoAudio) {
                            mainHandler.post { result.error("NO_AUDIO", e.message, null) }
                        } catch (e: AudioDecoder.Cancelled) {
                            mainHandler.post { result.error("CANCELLED", e.message, null) }
                        } catch (e: Throwable) {
                            Log.e(TAG, "decodeAudio failed", e)
                            mainHandler.post { result.error("DECODE", e.message ?: e.toString(), null) }
                        }
                    }, "dance-decode").start()
                }
                "decodePlaying" -> {
                    AudioDecoder.playing.set(call.arguments as? Boolean ?: false)
                    result.success(null)
                }
                "decodeCancel" -> {
                    AudioDecoder.cancelled.set(true)
                    result.success(null)
                }
                "frameRate" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("ARGS", "缺少参数", null)
                        return@setMethodCallHandler
                    }
                    Thread({
                        val fps = try {
                            frameRate(path)
                        } catch (e: Throwable) {
                            Log.w(TAG, "frameRate failed", e)
                            null
                        }
                        mainHandler.post { result.success(fps) }
                    }, "dance-fps").start()
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * 声音现在从哪里出（OPT-05 E3）：bluetooth、wired 或 speaker。起播延迟按它分开记。
     */
    /**
     * 系统报的输出延迟（毫秒，OPT-07 3.2）：AudioManager 的 getOutputLatency 是隐藏接口，用反射取；
     * 取不到返回 null，Dart 端用 200ms。蓝牙没校准过时拿它作声音提前量的默认值。
     */
    /**
     * OPT-08 2.5：两种取法都返回，Dart 端按 track → hidden → 200ms 的顺序用。
     * track：兼容发声方式的 AudioTrack 用 getTimestamp 量出来的（没用兼容方式或还没出过声时为 null）。
     * hidden：上面的反射接口。
     */
    private fun outputLatencies(): Map<String, Any?> =
        mapOf("track" to clicks.trackLatencyMs, "hidden" to outputLatency())

    private fun outputLatency(): Int? = try {
        val am = getSystemService(AUDIO_SERVICE) as AudioManager
        val m = AudioManager::class.java.getMethod("getOutputLatency", Int::class.javaPrimitiveType)
        (m.invoke(am, AudioManager.STREAM_MUSIC) as? Int)?.takeIf { it > 0 }
    } catch (e: Throwable) {
        Log.w(TAG, "outputLatency unavailable", e)
        null
    }

    // 插拔耳机、连上 / 断开蓝牙时告诉 Dart 端（OPT-07 3.2：下一拍起换用新输出方式的提前量）。
    private val deviceCallback by lazy {
        object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) = pushOutput()
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) = pushOutput()
        }
    }

    private fun pushOutput() {
        clicks.resetLatency() // 换了设备，输出延迟重新量（OPT-08 2.5）
        channel?.invokeMethod("audioOutputChanged", audioOutput())
    }

    /**
     * 声音设备（OPT-08 2.3）：routed 为 true 时 devices 是媒体声音实际走的设备（Android 13 及以上
     * getAudioDevicesForAttributes），否则是所有已连接的输出设备。每个设备给出种类
     * （bluetooth / sco / wired / speaker / other）和名字（getProductName，蓝牙按它分开记，OPT-08 2.4）。
     * 判成外放 / 有线 / 蓝牙在 Dart 端 classifyOutput 里做，有单元测试。
     */
    private fun audioOutput(): Map<String, Any?> {
        val am = getSystemService(AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            try {
                val attrs = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build()
                val routed = am.getAudioDevicesForAttributes(attrs)
                if (routed.isNotEmpty()) {
                    return mapOf("routed" to true, "devices" to routed.map(::deviceInfo))
                }
            } catch (e: Throwable) {
                Log.w(TAG, "getAudioDevicesForAttributes failed", e)
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val all = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            return mapOf("routed" to false, "devices" to all.map(::deviceInfo))
        }
        @Suppress("DEPRECATION")
        val kind = when {
            am.isWiredHeadsetOn -> "wired"
            am.isBluetoothA2dpOn -> "bluetooth"
            else -> "speaker"
        }
        return mapOf("routed" to false, "devices" to listOf(mapOf("kind" to kind, "name" to "")))
    }

    private fun deviceInfo(d: AudioDeviceInfo): Map<String, Any?> {
        val bt = mutableSetOf(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            bt += AudioDeviceInfo.TYPE_BLE_HEADSET
            bt += AudioDeviceInfo.TYPE_BLE_SPEAKER
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) bt += AudioDeviceInfo.TYPE_BLE_BROADCAST
        val wired = mutableSetOf(
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_DEVICE,
            AudioDeviceInfo.TYPE_LINE_ANALOG,
            AudioDeviceInfo.TYPE_AUX_LINE,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) wired += AudioDeviceInfo.TYPE_USB_HEADSET
        val kind = when (d.type) {
            in bt -> "bluetooth"
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "sco"
            in wired -> "wired"
            AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "speaker"
            else -> "other"
        }
        return mapOf("kind" to kind, "name" to (d.productName?.toString() ?: ""))
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val text = sharedText(intent) ?: return
        clearShare(intent)
        val ch = channel
        if (ch == null) pendingShare = text else ch.invokeMethod("sharedText", text)
    }

    /**
     * 视频的真实帧率。优先用文件里标的值；没有就按开头几十帧的时间戳算平均间隔。
     */
    private fun frameRate(path: String): Double? {
        val ex = MediaExtractor()
        try {
            ex.setDataSource(path)
            val track = selectTrack(ex, "video/")
            if (track < 0) return null
            val format = ex.getTrackFormat(track)
            if (format.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                val v = try {
                    format.getInteger(MediaFormat.KEY_FRAME_RATE).toDouble()
                } catch (_: ClassCastException) {
                    format.getFloat(MediaFormat.KEY_FRAME_RATE).toDouble()
                }
                if (v in 1.0..240.0) return v
            }
            val times = ArrayList<Long>()
            while (times.size < 61) {
                val t = ex.sampleTime
                if (t < 0) break
                times.add(t)
                if (!ex.advance()) break
            }
            if (times.size < 2) return null
            times.sort()
            val span = times.last() - times.first()
            if (span <= 0) return null
            val fps = (times.size - 1) * 1_000_000.0 / span
            return if (fps in 1.0..240.0) fps else null
        } finally {
            ex.release()
        }
    }

    /// 取过的分享从 intent 里清掉，之后重建页面不再当成新的分享。
    private fun clearShare(i: Intent?) {
        i?.removeExtra(Intent.EXTRA_TEXT)
    }

    private fun sharedText(i: Intent?): String? {
        if (i?.action != Intent.ACTION_SEND) return null
        if (i.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
        return i.getStringExtra(Intent.EXTRA_TEXT)
    }

    /**
     * 把 B 站 DASH 的视频流和音频流（都是分片 MP4）合并成一个普通 MP4。
     * 只是重新封装，不转码，几秒就能完成。
     */
    private fun mux(videoPath: String, audioPath: String, outPath: String) {
        val tmp = File("$outPath.part")
        tmp.delete()
        val v = MediaExtractor()
        val a = MediaExtractor()
        var muxer: MediaMuxer? = null
        try {
            v.setDataSource(videoPath)
            a.setDataSource(audioPath)
            val m = MediaMuxer(tmp.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = m
            val vIn = selectTrack(v, "video/")
            val aIn = selectTrack(a, "audio/")
            val vFormat = v.getTrackFormat(vIn)
            val aFormat = a.getTrackFormat(aIn)
            val vOut = m.addTrack(vFormat)
            val aOut = m.addTrack(aFormat)
            m.start()
            // 音频开头的前置填充（encoder delay）：新版安卓的 MediaExtractor 按 edit list 把它挪成
            // 负时间；旧版（Android 10 等）不挪，从 0 开始，文件里只标了 encoder-delay。旧版时自己挪，
            // 两种情况合并出来一样：真正的声音从 0 开始，和画面对齐（OPT-06）。
            val aDelay = if (aFormat.containsKey("encoder-delay")) aFormat.getInteger("encoder-delay") else 0
            val aRate = if (aFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) aFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 0
            val aShiftUs = if (aDelay > 0 && aRate > 0 && a.sampleTime >= 0) aDelay * 1_000_000L / aRate else 0L
            // 视频帧也可能是负时间（带 B 帧、按 edit list 挪过的 H.264）。视频帧不能丢（丢了整个 GOP 会花），
            // 这时音视频一起往后挪到 ≥ 0，音频挪完还是负的照旧丢掉。
            val vShiftUs = maxOf(0L, -minVideoPts(videoPath))

            val size = maxOf(
                inputSize(vFormat, 4 * 1024 * 1024),
                inputSize(aFormat, 256 * 1024),
            )
            val buf = ByteBuffer.allocateDirect(size)
            val info = MediaCodec.BufferInfo()
            var vDone = false
            var aDone = false
            var droppedAudio = 0
            var droppedVideo = 0
            // 按时间交错写入，播放器读起来更顺。
            while (!vDone || !aDone) {
                val vt = if (vDone) Long.MAX_VALUE else v.sampleTime + vShiftUs
                val at = if (aDone) Long.MAX_VALUE else a.sampleTime - aShiftUs + vShiftUs
                // 读完用 sampleTrackIndex 判断：时间戳可以是负的（OPT-06：音频按 edit list
                // 扣掉前置填充后开头几帧是负时间），不能当成"读完了"，否则整条音轨被丢掉。
                if (!vDone && v.sampleTrackIndex < 0) { vDone = true; continue }
                if (!aDone && a.sampleTrackIndex < 0) { aDone = true; continue }
                val useVideo = vt <= at
                val ex = if (useVideo) v else a
                buf.clear()
                val n = ex.readSampleData(buf, 0)
                if (n < 0) {
                    if (useVideo) vDone = true else aDone = true
                    continue
                }
                info.offset = 0
                info.size = n
                val pts = if (useVideo) vt else at
                if (pts < 0) {
                    // 旧版安卓的 MediaMuxer 遇到负时间戳会抛 IllegalArgumentException。负的音频是开头的
                    // 前置填充（播放时本来就扣掉），直接丢掉。视频已经整体挪过，正常不会再有负的
                    // （只看了开头 300 帧找最小时间戳，万一后面还有更小的才会走到这里）。
                    if (!useVideo) droppedAudio++ else droppedVideo++
                    ex.advance()
                    continue
                }
                info.presentationTimeUs = pts
                info.flags =
                    if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                m.writeSampleData(if (useVideo) vOut else aOut, buf, info)
                ex.advance()
            }
            m.stop()
            Log.i(TAG, "mux dropped negative-pts samples: audio=$droppedAudio video=$droppedVideo audioShift=${aShiftUs}us videoShift=${vShiftUs}us")
        } finally {
            try { muxer?.release() } catch (_: Exception) {}
            v.release()
            a.release()
        }
        // 直接改名覆盖，不先删旧的：改名失败时以前下好的那份还在（BUG-05 1.3）。
        replaceFile(tmp, File(outPath))
    }

    private fun replaceFile(from: File, to: File) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            java.nio.file.Files.move(
                from.toPath(), to.toPath(),
                java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                java.nio.file.StandardCopyOption.ATOMIC_MOVE,
            )
        } else if (!from.renameTo(to)) {
            // Linux 上 rename 会覆盖已有文件；失败了就是真的存不了。
            throw IllegalStateException("无法保存合并后的文件")
        }
    }

    /** 视频开头 300 帧里最小的时间戳（带 B 帧时第一帧不一定最小）。 */
    private fun minVideoPts(path: String): Long {
        val ex = MediaExtractor()
        try {
            ex.setDataSource(path)
            selectTrack(ex, "video/")
            var min = Long.MAX_VALUE
            for (i in 0 until 300) {
                if (ex.sampleTrackIndex < 0) break
                min = minOf(min, ex.sampleTime)
                if (!ex.advance()) break
            }
            return if (min == Long.MAX_VALUE) 0L else min
        } finally {
            ex.release()
        }
    }

    private fun selectTrack(ex: MediaExtractor, prefix: String): Int {
        for (i in 0 until ex.trackCount) {
            val mime = ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith(prefix)) {
                ex.selectTrack(i)
                return i
            }
        }
        throw IllegalStateException("文件里没有 $prefix 轨道")
    }

    private fun inputSize(f: MediaFormat, fallback: Int): Int =
        if (f.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) maxOf(f.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE), fallback) else fallback
}
