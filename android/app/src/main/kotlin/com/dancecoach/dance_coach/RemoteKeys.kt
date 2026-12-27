package com.dancecoach.dance_coach

import android.app.Activity
import android.content.Context
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbManager
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.View
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

private const val TAG = "DanceCoach"

/**
 * FEAT-08 免手遥控：外接设备（自拍器、翻页笔、键盘）的音量键、拍照键。
 *
 * 只管这几个键，因为只有这里能看出按键来自哪个设备；其他键 Flutter 自己收得到（要先 [takeFocus]）。
 * Dart 端说“开始拦”（播放页在最前面、没有弹窗）时才拦，拦下的键不再调音量，通知 Dart 端去做动作。
 * 在后台时系统不会把按键发给我们，onPause 不用处理。
 */
class RemoteKeys(private val context: Context) {
    private var channel: MethodChannel? = null

    /** Dart 端要不要拦。引擎销毁、Dart 端没人收时回到 false，不会一直吞用户的音量键。 */
    private var active = false

    /** “音量键当遥控”开关。 */
    private var volumeKeys = false

    /** 按下已经拦掉、等抬起的键（设备 + 键码）。重复和抬起跟着按下走，中途停止拦截也不会让系统只收到半截。 */
    private val held = HashSet<Pair<Int, Int>>()

    /** 能不能分清按键来自外接设备。 */
    private val externalSupported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    fun attach(messenger: BinaryMessenger) {
        val ch = MethodChannel(messenger, "dance_coach/remote")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "externalSupported" -> result.success(externalSupported)
                "intercept" -> {
                    active = call.argument<Boolean>("active") ?: false
                    volumeKeys = call.argument<Boolean>("volumeKeys") ?: false
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
        active = false
        held.clear()
    }

    /**
     * 窗口得到焦点时调用：把 View 焦点交给 Flutter 的画面，外接键盘的按键才送得到它。
     *
     * 用手指操作时系统不自动分配焦点，冷启动后谁都没有：第一下回车、方向键被系统拿去分配焦点，
     * F5、媒体键按几次都收不到。切到后台、选完视频再回来也一样：Flutter 在 onStop 里把画面藏起来，焦点就丢了。
     */
    fun takeFocus(activity: Activity) {
        val view = activity.findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID) ?: return
        // 按过外接键盘后，系统会给有焦点的 View 画一圈绿框，这里就是屏幕四周。
        // 用键盘打开 App 时等不到这里就画上了，主题里也关了一次（values-v26/styles.xml）。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) view.defaultFocusHighlightEnabled = false
        if (activity.currentFocus == null) view.requestFocus()
    }

    /** Activity 的 dispatchKeyEvent 先问这里；返回 true 表示拦下了。 */
    fun onKey(event: KeyEvent): Boolean {
        when (event.keyCode) {
            KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN,
            KeyEvent.KEYCODE_CAMERA, KeyEvent.KEYCODE_FOCUS -> {}
            else -> return false
        }
        val id = event.deviceId to event.keyCode
        when (event.action) {
            KeyEvent.ACTION_DOWN -> {
                if (event.repeatCount > 0) return id in held // 长按只算一次
                held.remove(id) // 切到后台时抬起可能丢了，以这次按下为准
                if (!shouldTake(event)) return false
                held.add(id)
                notifyDart(event)
                return true
            }
            KeyEvent.ACTION_UP -> return held.remove(id)
            else -> return false
        }
    }

    private fun shouldTake(event: KeyEvent): Boolean {
        if (!active) return false
        val volume = event.keyCode == KeyEvent.KEYCODE_VOLUME_UP || event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN
        // Android 10 以下分不清是谁按的，拍照键也看开关（默认关）。
        if ((volume || !externalSupported) && !volumeKeys) return false
        val device = event.device
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // 编号不大于 0 的是系统虚拟的键盘，例如 adb 发的按键。
            if (device == null || device.id <= 0 || !device.isExternal) return false
        }
        return !(volume && device != null && isAudioDevice(device))
    }

    private fun notifyDart(event: KeyEvent) {
        val args = mapOf(
            "keyCode" to event.keyCode,
            "external" to if (externalSupported) true else null,
            "time" to event.eventTime, // 按下的时间，和 Flutter 收到的按键事件同一个时钟
        )
        channel?.invokeMethod("key", args, object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (result == false) active = false
            }

            override fun error(code: String, message: String?, details: Any?) {
                Log.w(TAG, "remote key failed: $code $message")
            }

            // Dart 端没人收，例如热重启后还没打开播放页。
            override fun notImplemented() {
                active = false
            }
        })
    }

    /**
     * 按键的设备是不是耳机、音箱（需求 2.3 第 3 条：它们的音量键仍然调音量）。
     *
     * 3.5mm 耳机的线控走手机内置的输入设备，不算外接，Android 10 以上到不了这里。这里认两种：
     * 1. USB 耳机：线控和声音是同一个 USB 设备，按厂家、产品编号找到它，看有没有音频接口（列 USB 设备不用申请权限）；
     * 2. 名字和当前的 USB、蓝牙声音输出对得上：有的蓝牙耳机、音箱把音量键做成键盘。
     *
     * 认不出来时当作遥控器：自拍器的编号、名字常常是乱填的，反过来“认不出就不拦”会让很多自拍器没用。
     * 不用 InputDevice.hasMicrophone()：它看的是系统里的设备配置，不是真的有没有麦克风。
     */
    private fun isAudioDevice(device: InputDevice): Boolean = try {
        isUsbAudio(device) || isAudioOutput(device.name)
    } catch (e: Exception) {
        Log.w(TAG, "isAudioDevice failed", e)
        false
    }

    private fun isUsbAudio(device: InputDevice): Boolean {
        if (device.vendorId == 0 && device.productId == 0) return false
        val usb = context.getSystemService(Context.USB_SERVICE) as? UsbManager ?: return false
        return usb.deviceList.values.any { d ->
            d.vendorId == device.vendorId && d.productId == device.productId &&
                (0 until d.interfaceCount).any { d.getInterface(it).interfaceClass == UsbConstants.USB_CLASS_AUDIO }
        }
    }

    private fun isAudioOutput(inputName: String): Boolean {
        val name = plain(inputName)
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        return am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { d ->
            // 只比这几种：手机扬声器、有线耳机的 productName 是手机型号。旧系统不会给出后面几种，不用判断版本。
            val external = when (d.type) {
                AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET,
                AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLE_SPEAKER -> true
                else -> false
            }
            val output = plain(d.productName?.toString().orEmpty())
            // 太短的名字容易碰巧包含在别的名字里。
            external && minOf(name.length, output.length) >= 4 && (name in output || output in name)
        }
    }

    /** 同一个设备在输入、声音两边报的名字，大小写、空格和前后缀（“ Keyboard”“USB-Audio - ”）常常不一样。 */
    private fun plain(name: String): String = name.lowercase().filter { it.isLetterOrDigit() }
}
