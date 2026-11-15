package com.movo.input

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothHidDevice
import android.bluetooth.BluetoothHidDeviceAppQosSettings
import android.bluetooth.BluetoothHidDeviceAppSdpSettings
import android.bluetooth.BluetoothProfile
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/**
 * 软件 B：手机当电视的蓝牙键盘 / 触控板。
 *
 * 与软件 A（MoVo PC 的 WS / 端口 / PC 服务）完全无关。
 * 注册顶层集合：键盘 Report 1 + Consumer Control Report 2 + 鼠标 Report 3
 * + 手柄 Report 4（enableGamepadCollection 可关）。
 * 子类仍用 SUBCLASS1_KEYBOARD（不用 combo），避免电视整包拒收描述符；
 * 主机走 report protocol 时三个集合都可用，只有协商到 boot protocol 才只认键盘。
 * 原生层只透传字节，键码 / usage / 指针位移全在 Dart，换映射不必重编。
 */
class BluetoothHidController(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    private val method = MethodChannel(messenger, "movo/bt_hid")
    private val events = EventChannel(messenger, "movo/bt_hid_state")

    private var sink: EventChannel.EventSink? = null
    private val TAG = "MoVoHid"
    private val prefs by lazy {
        activity.getSharedPreferences("movo_bt_hid", android.content.Context.MODE_PRIVATE)
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val mainExecutor = Executor { cmd -> mainHandler.post(cmd) }

    private val adapter: BluetoothAdapter? = BluetoothAdapter.getDefaultAdapter()
    private var hid: BluetoothHidDevice? = null
    private var host: BluetoothDevice? = null
    private var pendingStart: MethodChannel.Result? = null
    private var binding = false
    private var registered = false
    private var stateName = "idle"
    private var caps = false
    private var num = false
    private var scroll = false

    /**
     * 旧主机兼容：部分老电视（实测坚果 H70 / Android 5.1 + Realtek 栈）在配对时
     * 缓存过一次 HID 描述符后就再也不重新读 SDP，宿主的 Report ID 表被钉死在
     * 「ID1 = 4 字节鼠标、ID2 = 2 字节键盘」，我们声明的「ID1 = 8 字节键盘」过去
     * 会被当成鼠标解析（第 3 字节落到 REL_Y）。
     *
     * 打开后：键盘报文改写为 id=2 的 2 字节（修饰键 + 单键码），Consumer 报文
     * 直接丢弃（旧主机的描述符里没有 Consumer 集合）。代价是桌面/语音/静音/
     * 播放这几个遥控键失效，重新配对刷新描述符后关掉即可。
     */
    private var legacyHost: Boolean = false

    init {
        legacyHost = prefs.getBoolean("legacy_host", false)
        events.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
                emit()
            }

            override fun onCancel(arguments: Any?) {
                sink = null
            }
        })

        method.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> start(result)
                    "stop" -> {
                        dispose()
                        result.success(null)
                    }
                    "sendReport" -> sendReport(call.argument("id"), call.argument("bytes"), result)
                    "pairedDevices" -> pairedDevices(result)
                    "connect" -> connect(call.argument("address"), result)
                    "lastHost" -> lastHost(result)
                    "hostHistory" -> hostHistory(result)
                    "setLegacy" -> {
                        legacyHost = call.argument<Boolean>("on") == true
                        prefs.edit().putBoolean("legacy_host", legacyHost).apply()
                        Log.d(TAG, "legacyHost=$legacyHost")
                        emit()
                        result.success(legacyHost)
                    }
                    "disconnect" -> {
                        host?.let { hid?.disconnect(it) }
                        host = null
                        stateName = "registered"
                        emit()
                        result.success(null)
                    }
                    "openBluetoothSettings" -> {
                        activity.startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("bt_error", e.message, null)
            }
        }
    }

    // ---- HID report descriptor -------------------------------------------------
    // 集合分三层，Report ID 各自独立：
    //   Report 1 键盘     8B = 修饰键 + 保留 + 6 键码，带 LED output
    //   Report 2 Consumer 16 位 usage 数组（小端 2B），范围 0x0000-0x03FF
    //   Report 3 鼠标     4B = 按键位 + REL_X + REL_Y + 滚轮
    // Report 3 是「真指针」的来源：电视框架据此创建带 REL 轴的输入设备并画光标。
    // 小米 MiTV2-49 上自带 eventserver-Mouse（REL_X/REL_Y + BTN_LEFT），说明框架
    // 本身支持指针；此前只注册键盘 + Consumer，所以电视永远不显示光标。
    private fun hidBytes(vararg values: Int): ByteArray =
        ByteArray(values.size) { i -> values[i].toByte() }

    /**
     * 附加集合开关。
     *
     * 2026-11-14 定论：坚果 H70 的「按键串位」根因不在多 Report ID，而在宿主把
     * 配对时的描述符缓存进了 /data/misc/bluedroid/bt_config.xml（HidDescriptor
     * 111B / HidSubClass 0xC0），重连不再读 SDP，于是缓存与实时报文对不上。
     * 缓存改成与 App 一致的描述符后，三集合（键盘 1 / Consumer 2 / 鼠标 3）
     * 可以正常工作，桌面、语音、静音、播放这几个走 Consumer 的键才有定义。
     *
     * 纯键盘（65B）仍然是 legacyHost 兼容路径的兜底：那种宿主只认 2 字节键盘报文。
     */
    private val enableExtraCollections = true

    private val keyboardCollection: ByteArray = hidBytes(
        // Generic Desktop / Keyboard
        0x05, 0x01, 0x09, 0x06, 0xA1, 0x01,
        0x85, 0x01,
        0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7,
        0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
        0x95, 0x01, 0x75, 0x08, 0x81, 0x01,
        0x95, 0x05, 0x75, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x91, 0x02,
        0x95, 0x01, 0x75, 0x03, 0x91, 0x01,
        0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x25, 0x65,
        0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x81, 0x00,
        0xC0,
    )

    private val consumerCollection: ByteArray = hidBytes(
        // Consumer Control
        0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01,
        0x85, 0x02,
        0x15, 0x00, 0x26, 0xFF, 0x03,
        0x19, 0x00, 0x2A, 0xFF, 0x03,
        0x75, 0x10, 0x95, 0x01, 0x81, 0x00,
        0xC0,
    )

    private val mouseCollection: ByteArray = hidBytes(
        // Generic Desktop / Mouse（相对坐标指针）
        0x05, 0x01, 0x09, 0x02, 0xA1, 0x01,
        0x85, 0x03,
        0x09, 0x01, 0xA1, 0x00,
        // 三键：左 / 右 / 中，各自 1 bit，补齐 5 bit
        0x05, 0x09, 0x19, 0x01, 0x29, 0x03,
        0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01, 0x81, 0x02,
        0x95, 0x01, 0x75, 0x05, 0x81, 0x01,
        // X / Y / 滚轮，相对值 -127..127
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38,
        0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06,
        0xC0,
        0xC0,
    )

    /**
     * 手柄集合（Report ID 4），报文 14 字节，字节布局照抄 Bluke
     * `bluetooth/GamepadReport.kt` 的 buildGamepadReport（只改 Report ID）：
     *   byte0-2  19 个按钮位图（bit0-18：L3=10 / R3=11 / Guide=16 / Share=17 / Touchpad=18）
     *   byte3    低 4 位 Hat Switch（0-7，15 = null state），高 4 位 padding
     *   byte4-13 五根 16 位轴 X / Y / Z / Rx / Rz，逻辑范围 0..65535（中值 32767），
     *            Android 模式下 Z/Rz 当右摇杆、Rx 镜像右 X（Chromium 会优先认 Rx）
     *
     * ⚠️ 风险：描述符一旦追加，配对时缓存过旧描述符的宿主（如坚果 H70，见
     * docs/BT_HID_TROUBLESHOOTING.md 第 3 节）会按旧表解析手柄报文——
     * 需要在主机上「忘记此设备」重新配对才能吃到新集合。
     */
    private val enableGamepadCollection = true

    private val gamepadCollection: ByteArray = hidBytes(
        // Generic Desktop / Gamepad
        0x05, 0x01, 0x09, 0x05, 0xA1, 0x01,
        0x85, 0x04,
        // 19 个按钮（Button 页 usage 1..19），每位 1 bit
        0x05, 0x09, 0x19, 0x01, 0x29, 0x13,
        0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x13, 0x81, 0x02,
        // 补齐 byte0-2 的 5 个 padding bit
        0x75, 0x01, 0x95, 0x05, 0x81, 0x03,
        // Hat Switch：0-7 + null state（15），带角度物理值
        0x05, 0x01, 0x09, 0x39,
        0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3B, 0x01, 0x65, 0x14,
        0x75, 0x04, 0x95, 0x01, 0x81, 0x42,
        0x65, 0x00, 0x75, 0x04, 0x95, 0x01, 0x81, 0x03,
        // 五根 16 位轴：X(左摇杆X) Y(左摇杆Y) Z(右摇杆X) Rx(右摇杆Y/镜像) Rz(Android 右摇杆Y)
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x32, 0x09, 0x33, 0x09, 0x35,
        0x15, 0x00, 0x27, 0xFF, 0xFF, 0x00, 0x00,
        0x75, 0x10, 0x95, 0x05, 0x81, 0x02,
        0xC0,
    )

    private val descriptor: ByteArray = run {
        val base =
            if (enableExtraCollections) keyboardCollection + consumerCollection + mouseCollection
            else keyboardCollection
        if (enableGamepadCollection) base + gamepadCollection else base
    }

    // ---- 权限 -----------------------------------------------------------------
    private fun requiredPermissions(): Array<String> {
        val perms = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            perms += Manifest.permission.BLUETOOTH_CONNECT
            perms += Manifest.permission.BLUETOOTH_SCAN
        } else {
            perms += Manifest.permission.BLUETOOTH
            perms += Manifest.permission.BLUETOOTH_ADMIN
            // API 28-30：HID profile / 扫描还需要定位权限，否则 getProfileProxy 静默失败
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                perms += Manifest.permission.ACCESS_FINE_LOCATION
            }
        }
        return perms.toTypedArray()
    }

    private fun hasPermissions(): Boolean = requiredPermissions().all {
        activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }

    private fun start(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            result.error("unsupported", "BluetoothHidDevice 需要 Android 9 (API 28) 及以上", null)
            return
        }
        if (adapter == null) {
            result.error("no_adapter", "本机没有蓝牙适配器", null)
            return
        }
        if (adapter?.isEnabled != true) {
            result.error("bt_off", "请先打开蓝牙", null)
            return
        }
        if (!hasPermissions()) {
            pendingStart = result
            activity.requestPermissions(requiredPermissions(), REQ_BT)
            return
        }
        beginStart(result)
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != REQ_BT) return
        val pending = pendingStart ?: return
        pendingStart = null
        if (grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }) {
            beginStart(pending)
        } else {
            stateName = "error"
            emit("蓝牙权限被拒绝")
            pending.error("permission", "蓝牙权限被拒绝", null)
        }
    }

    @SuppressLint("MissingPermission")
    private fun beginStart(result: MethodChannel.Result) {
        if (hid != null && registered) {
            emit()
            result.success("already_registered")
            return
        }
        binding = true
        stateName = "registering"
        emit("正在注册 HID 设备")
        val ok = adapter?.getProfileProxy(
            activity,
            object : BluetoothProfile.ServiceListener {
                override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
                    if (profile != BluetoothProfile.HID_DEVICE) return
                    hid = proxy as BluetoothHidDevice
                    registerApp(result)
                }

                override fun onServiceDisconnected(profile: Int) {
                    hid = null
                    registered = false
                    binding = false
                    // 服务断开 = 主机通道没了，三灯同断连路径一起归零。
                    resetLeds()
                    stateName = "idle"
                    emit("HID profile 已断开")
                }
            },
            BluetoothProfile.HID_DEVICE,
        ) == true
        if (!ok) {
            binding = false
            stateName = "error"
            emit("getProfileProxy 失败")
            result.error("no_profile", "本机不支持 Bluetooth HID Device 角色", null)
        }
    }

    @SuppressLint("MissingPermission")
    private fun registerApp(result: MethodChannel.Result) {
        val h = hid ?: return
        val settings = BluetoothHidDeviceAppSdpSettings(
            "MoVo Keyboard & Gamepad",
            "Bluetooth Keyboard",
            "MoVo",
            BluetoothHidDevice.SUBCLASS1_KEYBOARD,
            descriptor,
        )
        Log.d(TAG, "sdp name=${settings.name} subclass=0x${Integer.toHexString(BluetoothHidDevice.SUBCLASS1_KEYBOARD.toInt())} desc=${descriptor.size}B ${descriptor.joinToString("") { "%02x".format(it) }}")
        // SDP 里的产品名 = PC「设备和打印机」/「游戏控制器」里显示的名字。
        // 这里必须带 Gamepad 字样：描述符已经注册了四集合（含 Report 4 手柄），
        // 只叫 "MoVo Keyboard" 会让用户在游戏控制器列表里认不出这块手柄。
        // compileSdk 36 的 stub 只暴露带 Executor 的 5 参数签名（API 33+）。
        // API 28-32 的运行时只有旧的 4 参数签名，反射兜底以免 NoSuchMethodError。
        var accepted: Boolean = doRegisterApp(h, settings)
        Log.d(TAG, "registerApp accepted=$accepted")
        if (!accepted) {
            // 上一次进程被强杀时可能没注销，服务端 uid 记录残留 → 先注销再试一次。
            try {
                h.unregisterApp()
                Log.d(TAG, "unregisterApp sent after reject")
            } catch (e: Exception) {
                Log.w(TAG, "unregisterApp failed: ${e.message}")
            }
            Thread.sleep(400)
            accepted = doRegisterApp(h, settings)
            Log.d(TAG, "registerApp retry accepted=$accepted")
        }
        if (!accepted) {
            stateName = "error"
            emit("registerApp 被拒绝")
            result.error("register_failed", "registerApp 返回 false", null)
        } else {
            result.success("registering")
        }
    }

    /** API 33+ 用 5 参数签名，28-32 只有 4 参数签名，反射兜底。 */
    @SuppressLint("MissingPermission")
    private fun doRegisterApp(h: BluetoothHidDevice, settings: BluetoothHidDeviceAppSdpSettings): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            h.registerApp(settings, null, null, mainExecutor, callback)
        } else {
            try {
                val legacy = BluetoothHidDevice::class.java.getMethod(
                    "registerApp",
                    BluetoothHidDeviceAppSdpSettings::class.java,
                    BluetoothHidDeviceAppQosSettings::class.java,
                    BluetoothHidDeviceAppQosSettings::class.java,
                    BluetoothHidDevice.Callback::class.java,
                )
                legacy.invoke(h, settings, null, null, callback) as? Boolean ?: false
            } catch (e: Exception) {
                Log.w(TAG, "legacy registerApp failed: ${e.message}")
                false
            }
        }

    // ---- 回调 -----------------------------------------------------------------
    private val callback = object : BluetoothHidDevice.Callback() {
        @SuppressLint("MissingPermission")
        override fun onAppStatusChanged(pluggedDevice: BluetoothDevice?, isRegistered: Boolean) {
            Log.d(TAG, "onAppStatusChanged registered=$isRegistered host=${pluggedDevice?.address}")
            registered = isRegistered
            binding = false
            if (pluggedDevice != null) host = pluggedDevice
            // 注销 = 已经没有宿主能给我们回 LED 了，三灯必须归零，
            // 否则顶栏会一直挂着上一个主机的假状态。
            if (!isRegistered) resetLeds()
            stateName = if (isRegistered) "registered" else "idle"
            emit(if (isRegistered) "已注册，等待主机连接" else "已注销")
        }

        override fun onConnectionStateChanged(device: BluetoothDevice, state: Int) {
            when (state) {
                BluetoothProfile.STATE_CONNECTED -> {
                    host = device
                    stateName = "connected"
                    emit("已连接")
                }
                BluetoothProfile.STATE_DISCONNECTED -> {
                    // 断连必须复位三灯：LED 状态只由主机回传，主机走了就作废。
                    // 真机现象：拔掉/断连后顶栏 SCR 仍亮绿（截图证据），属假状态。
                    resetLeds()
                    stateName = "registered"
                    emit("连接已断开")
                }
                BluetoothProfile.STATE_CONNECTING -> {
                    stateName = "connecting"
                    emit("连接中")
                }
            }
        }

        override fun onSetReport(device: BluetoothDevice, type: Byte, id: Byte, data: ByteArray) {
            if (type == BluetoothHidDevice.REPORT_TYPE_OUTPUT && id == 1.toByte()) {
                parseLed(data)
            }
            // 主机下发 output report 后要回一个 success，否则部分主机会等待超时
            try {
                hid?.reportError(device, BluetoothHidDevice.ERROR_RSP_SUCCESS)
            } catch (_: Exception) {
            }
        }

        override fun onInterruptData(device: BluetoothDevice, reportId: Byte, data: ByteArray) {
            if (reportId == 1.toByte()) parseLed(data)
        }

        override fun onGetReport(device: BluetoothDevice, type: Byte, id: Byte, bufferSize: Int) {}

        override fun onSetProtocol(device: BluetoothDevice, protocol: Byte) {}

        override fun onVirtualCableUnplug(device: BluetoothDevice) {
            // 虚拟拔线等价于断连：主机已经不再持有这条 HID 通道，三灯作废。
            resetLeds()
            stateName = "registered"
            emit("主机虚拟拔线")
        }
    }

    /**
     * 复位三灯（caps / num / scroll）。
     *
     * 这三个值**只**来自主机下发的 output report（见 [parseLed]），一旦主机不在了
     * 它们就是假状态：真机（PHW110 + Windows PC）实测，断开连接后 App 顶栏仍然
     * 亮着断开前的 SCR / CAPS / NUM，用户会以为主机当前就是这个状态。
     * 所有「主机已经不在了」的路径（断连 / 注销 / 主机虚拟拔线）都要调这里再 emit。
     */
    private fun resetLeds() {
        caps = false
        num = false
        scroll = false
    }

    private fun parseLed(data: ByteArray?) {
        if (data == null || data.isEmpty()) return
        val byte = if (data.size > 1 && data[0] == 1.toByte()) data[1].toInt() else data[0].toInt()
        num = (byte and 0x01) != 0
        caps = (byte and 0x02) != 0
        scroll = (byte and 0x04) != 0
        emit()
    }

    // ---- 报文透传 -------------------------------------------------------------
    @SuppressLint("MissingPermission")
    private fun sendReport(id: Int?, bytes: List<Int>?, result: MethodChannel.Result) {
        if (id == null || bytes == null) {
            result.error("bad_args", "缺少 id / bytes", null)
            return
        }
        val dev = host
        val h = hid
        if (dev == null || h == null || !registered) {
            result.success(false)
            return
        }
        val payload = ByteArray(bytes.size) { i -> bytes[i].toByte() }
        // 旧主机兼容映射：详见 legacyHost 注释。
        // 注意：legacyHost 路径只改写键盘(id=1)报文、丢弃 Consumer(id=2)报文，
        // 鼠标(id=3)与手柄(id=4)原样透传——旧主机的缓存描述符里没有这些集合，
        // 报文会被忽略，不会引起串位（Bluke 同款做法）。
        var outId = id
        var out = payload
        if (legacyHost) {
            if (id == kReportKeyboardId && payload.size == 8) {
                // 8 字节键盘 → [修饰键, 第一个非零键码]
                var key = 0
                for (i in 2 until payload.size) {
                    if (payload[i].toInt() != 0) {
                        key = payload[i].toInt() and 0xFF
                        break
                    }
                }
                outId = kReportLegacyKeyboardId
                out = byteArrayOf(payload[0], key.toByte())
            } else if (id == kReportConsumerId) {
                // 旧主机描述符里没有 Consumer 集合，发了也只会被当成键盘第 1 字节
                result.success(false)
                return
            }
        }
        val ok = try {
            h.sendReport(dev, outId, out)
        } catch (e: Exception) {
            Log.w(TAG, "sendReport 异常 id=$outId", e)
            false
        }
        // 现场排障用：id + 字节 + 是否被协议栈接受，对应 adb logcat -s MoVoHid
        if (!ok) Log.w(TAG, "sendReport 被拒 id=$outId len=${out.size}")
        else Log.d(TAG, "sendReport id=$outId len=${out.size} ${hex(out)}" +
            if (legacyHost) " (compat)" else "")
        result.success(ok)
    }

    private fun hex(b: ByteArray): String =
        b.joinToString(" ") { String.format("%02X", it) }

    @SuppressLint("MissingPermission")
    private fun pairedDevices(result: MethodChannel.Result) {
        val list = adapter?.bondedDevices
            ?.map { mapOf("name" to (it.name ?: "未知设备"), "address" to it.address) }
            ?: emptyList()
        Log.d(TAG, "bondedDevices=${list.size} ${list.map { it["name"] }}")
        result.success(list)
    }

    @SuppressLint("MissingPermission")
    private fun connect(address: String?, result: MethodChannel.Result) {
        if (address.isNullOrBlank()) {
            result.success(false)
            return
        }
        // 有的 OEM/系统版本 getBondedDevices() 只吐一部分（这台 OPPO 只返回 2 台，
        // 卧室的坚果不在里面），所以配不到的地址再用 getRemoteDevice 兜底。
        val bonded = adapter?.bondedDevices?.firstOrNull { it.address.equals(address, true) }
        val dev = bonded ?: try {
            adapter?.getRemoteDevice(address)
        } catch (e: Exception) {
            Log.w(TAG, "getRemoteDevice 失败 $address", e)
            null
        }
        if (dev == null) {
            result.success(false)
            return
        }
        host = dev
        stateName = "connecting"
        emit("连接中")
        val ok = try {
            hid?.connect(dev) == true
        } catch (e: SecurityException) {
            Log.w(TAG, "connect security: ${e.message}")
            false
        }
        if (ok) {
            prefs.edit().putString("last_host", dev.address).apply()
            bumpHistory(dev.address)
        }
        Log.d(TAG, "connect $address bonded=${bonded != null} registered=$registered ok=$ok")
        result.success(ok)
    }

    private fun lastHost(result: MethodChannel.Result) {
        result.success(prefs.getString("last_host", "") ?: "")
    }

    /**
     * 连接历史：最近连成功的排最前，重复地址提到队首，最多留 12 条。
     *
     * 选中一个主机页时按这份顺序排列表——之前只按系统配对列表的原始顺序，
     * 十几台设备里想找刚才用的那台得往下翻，最后那台甚至被列表底边切掉。
     */
    private fun bumpHistory(address: String) {
        if (address.isBlank()) return
        val old = (prefs.getString("host_history", "") ?: "")
            .split(',')
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.equals(address, ignoreCase = true) }
        val next = (listOf(address) + old).take(12)
        prefs.edit().putString("host_history", next.joinToString(",")).apply()
        Log.d(TAG, "hostHistory=${next.joinToString(",")}")
    }

    private fun hostHistory(result: MethodChannel.Result) {
        val list = (prefs.getString("host_history", "") ?: "")
            .split(',')
            .map { it.trim() }
            .filter { it.isNotEmpty() }
        result.success(list)
    }

    @SuppressLint("MissingPermission")
    private fun emit(message: String? = null) {
        mainHandler.post {
            sink?.success(
                mapOf(
                    "state" to stateName,
                    "device" to (host?.name ?: ""),
                    "caps" to caps,
                    "num" to num,
                    "scroll" to scroll,
                    "legacy" to legacyHost,
                    "message" to (message ?: ""),
                ),
            )
        }
    }

    @SuppressLint("MissingPermission")
    fun dispose() {
        try {
            if (registered) hid?.unregisterApp()
            host?.let { hid?.disconnect(it) }
            hid?.let { adapter?.closeProfileProxy(BluetoothProfile.HID_DEVICE, it) }
        } catch (_: Exception) {
        }
        hid = null
        host = null
        registered = false
        binding = false
        // 会话结束，别把上一台主机的 LED 状态留给下一次 start。
        resetLeds()
        stateName = "idle"
    }

    private companion object {
        const val REQ_BT = 0x4D58

        // HID Report ID（与 lib/bt/hid_codes.dart 里的 kReport* 保持一致）
        const val kReportKeyboardId = 1
        const val kReportConsumerId = 2
        const val kReportGamepadId = 4

        /** 旧主机（combo 描述符）眼里的键盘 Report ID。 */
        const val kReportLegacyKeyboardId = 2
    }
}
