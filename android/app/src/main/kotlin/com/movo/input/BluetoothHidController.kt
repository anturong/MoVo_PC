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
import java.util.Locale
import java.util.concurrent.Executor
import org.json.JSONObject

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
     *
     * ⚠️ 这个开关是**设备级**的（B1）：真值按当前主机的蓝牙地址存在
     * [kOverridesKey] 表里，由 [applyHostOverride] 在连上新主机时恢复。绝对不能
     * 再退回全局单布尔 —— 在坚果 H70 上开过 Compat 之后换到 Windows PC 依然
     * 带着，Compat 把键盘报文改写成 id=2 的 2 字节，标准主机当 Consumer 解析，
     * PC 上一个字都打不出来（实测日志 `sendReport id=2 len=2 00 39 (compat)`）。
     */
    private var legacyHost: Boolean = false

    /**
     * 当前 legacyHost 的来历：`auto`（机型档案匹配 / 安全默认）或 `manual`
     * （用户手动改过）。顶栏 chip 靠它区分「自动 / 手动」，与 [kOverridesKey]
     * 表里同名字段的语义一致。
     */
    private var legacySource: String = kSourceAuto

    init {
        // 旧全局 key `legacy_host` 直接丢弃，不迁移（理由见 migrateLegacyGlobalFlag）。
        migrateLegacyGlobalFlag()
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
                        setLegacy(
                            call.argument<Boolean>("on") == true,
                            call.argument<String>("source") ?: kSourceManual,
                            result,
                        )
                    }
                    // 设备级记忆表：整表读取（Dart 侧用来恢复 nav / dpad）。
                    "getOverrides" -> result.success(loadOverrides().toString())
                    "clearOverride" -> result.success(clearOverride(call.argument<String>("address") ?: ""))
                    "setOverrideField" -> result.success(
                        setOverrideField(
                            call.argument<String>("address") ?: "",
                            call.argument<String>("field") ?: "",
                            call.argument<String>("value") ?: "",
                        ),
                    )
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
            // 系统把主机挂了上来（冷启动 / 后台重连）：也要按地址恢复设备级配置，
            // 不能只依赖 connect() 那条路径 —— 那时 Dart 可能还没起来。
            if (pluggedDevice != null) applyHostOverride(pluggedDevice.address)
            emit(if (isRegistered) "已注册，等待主机连接" else "已注销")
        }

        override fun onConnectionStateChanged(device: BluetoothDevice, state: Int) {
            when (state) {
                BluetoothProfile.STATE_CONNECTED -> {
                    host = device
                    stateName = "connected"
                    // 主机发起的连接（不是我们点 Reconnect）同样恢复该设备的配置。
                    applyHostOverride(device.address)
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
            // B5：换主机后三灯必须先归零。LED 状态只由「上一台」主机回传过，
            // 新主机还没说话，顶着旧状态就是假信息（真机截图里 SCR 残留成绿）。
            resetLeds()
            prefs.edit().putString("last_host", dev.address).apply()
            bumpHistory(dev.address)
            // B1/B2：按目标地址恢复设备级配置，原生自主生效并 emit。
            applyHostOverride(dev.address)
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

    // ---- 设备级配置记忆 -------------------------------------------------------
    //
    // 一张表记住「哪台主机该怎么发报文」，单 JSON key 存在 SharedPreferences 里：
    //   { "AA:BB:CC:DD:EE:FF": { "legacy": true, "nav": "remote",
    //                            "dpad": "native", "source": "manual" } }
    // 字段名与 Dart 侧 lib/bt/host_override.dart 逐一对齐。
    //
    // 为什么必须按地址、而不是全局或按名字：
    //  * 全局 → 坚果 H70 上开过 Compat 之后换到 Windows PC 依然带着，PC 上打不出字；
    //  * 按蓝牙名 → 同品牌不同型号（坚果 M4 要 Std / G9 要 Compat）互相覆盖，
    //    宿主改个名字还会丢记忆；
    //  * 按地址 → 一台一条，换机器各自独立，谁也不覆盖谁。
    //
    // 表是**增量生长**的形状：没有条目 = 没记忆，[applyHostOverride] 走
    // legacy=false（Std）这个安全默认。不存在「必须凑齐所有机型才能工作」的分支，
    // 也不需要迁移脚本，随时可加条目、可单独清一台。

    /** 读整表；坏数据退化成空表（读记忆失败最多回到默认值，不能让键盘塌掉）。 */
    private fun loadOverrides(): JSONObject {
        val raw = prefs.getString(kOverridesKey, "") ?: ""
        if (raw.isBlank()) return JSONObject()
        return try {
            JSONObject(raw)
        } catch (e: Exception) {
            Log.w(TAG, "device_overrides 解析失败，按空表处理: ${e.message}")
            JSONObject()
        }
    }

    private fun saveOverrides(all: JSONObject) {
        prefs.edit().putString(kOverridesKey, all.toString()).apply()
    }

    /** 地址规范化：统一大写，避免 Dart 写小写、原生读大写变成「两份记忆」。 */
    private fun canonicalAddress(address: String): String =
        address.trim().uppercase(Locale.US)

    /** 大小写不敏感地找已存在的 key（历史数据可能是小写）。 */
    private fun findOverrideKey(all: JSONObject, address: String): String? {
        val want = canonicalAddress(address)
        if (want.isEmpty()) return null
        val it = all.keys()
        while (it.hasNext()) {
            val key = it.next()
            if (canonicalAddress(key) == want) return key
        }
        return null
    }

    /** 读一条记忆；没有返回 null（= 没记忆）。 */
    private fun readOverride(address: String): JSONObject? {
        if (address.isBlank()) return null
        val all = loadOverrides()
        val key = findOverrideKey(all, address) ?: return null
        return all.optJSONObject(key)
    }

    /**
     * 写单个字段。`source` 记录这次写入的来历（manual / auto），顶栏 chip
     * 靠它显示「手动 / 自动」。同一条目里 source 只有一份（表结构这么定的），
     * 语义是「这条记忆最近一次写入的来源」。
     */
    private fun writeOverride(address: String, field: String, value: Any, source: String): Boolean {
        val key = canonicalAddress(address)
        if (key.isEmpty()) return false
        val all = loadOverrides()
        val found = findOverrideKey(all, key)
        val entry = found?.let { all.optJSONObject(it) } ?: JSONObject()
        entry.put(field, value)
        entry.put("source", if (source == kSourceManual) kSourceManual else kSourceAuto)
        // 大小写不同的旧 key 必须先删掉再写规范 key：`findOverrideKey` 的注释
        // 明说「历史数据可能是小写」，写入侧不闭环的话同一台设备会留两条，
        // readOverride 取迭代序第一条就可能读到旧值（改了 Compat 却不生效）。
        // found == key 时 remove 后再 put 同一个 key，无副作用。
        found?.let { all.remove(it) }
        all.put(key, entry)
        saveOverrides(all)
        Log.d(TAG, "override[$key].$field=$value source=$source")
        return true
    }

    /**
     * 按目标主机地址把设备级记忆落到内存开关上，并 emit。
     *
     * **原生必须能独立生效**：连上新主机时自己查表，不能等 Dart 侧下发 ——
     * App 冷启动 / 后台被系统重连时 Dart 可能还没跑起来，等下发就会先带着
     * 上一台设备（或旧全局值）的 Compat 打一堆废报文出去。
     *
     * 查不到条目 = 没记忆 → legacy=false（Std）安全默认。
     */
    private fun applyHostOverride(address: String?) {
        val entry = if (address.isNullOrBlank()) null else readOverride(address)
        if (entry != null && entry.has("legacy")) {
            legacyHost = entry.optBoolean("legacy", false)
            legacySource = if (entry.optString("source", kSourceAuto) == kSourceManual) {
                kSourceManual
            } else {
                kSourceAuto
            }
        } else {
            // 没记忆 → Std。绝不复用上一个主机 / 旧全局的值（串味 bug 的根源）。
            legacyHost = false
            legacySource = kSourceAuto
        }
        Log.d(TAG, "applyHostOverride ${address ?: "-"} legacy=$legacyHost source=$legacySource")
        emit()
    }

    /**
     * 当前「选中的」主机地址，没有则为空串。
     *
     * ⚠️ 口径（刻意这么定，不是漏了）：这里的「未选中主机」= **从未连过任何设备**
     * （host 为 null），而不是「刚刚断开」。[STATE_DISCONNECTED] 与
     * [onVirtualCableUnplug] 都**不**清 host，`connect()` 也在拿到 ok 之前就先
     * `host = dev`（见 [connect]），所以断开之后本函数仍返回上一台设备的地址。
     *
     * 为什么保留：断开后顶栏仍显示那台设备的名字，此时用户点 Compat，意图明确
     * 就是「针对这台设备」，落表到它名下是正确的归属；如果断开就清 host，emit 的
     * `device` / `address` 会立刻变空，顶栏退化成「未连接设备」，用户反而失去
     * 上下文，也没法对着「刚才那台」改设置。
     *
     * 这与「不得把改动错记到别的设备头上」的约束不冲突：能走到这里的地址只有
     * 「刚连过 / 正在连」的那一台，不存在拿 A 的地址去改 B 的路径；真正危险的是
     * 「完全没地址却随便挑一个」（早期版本的空地址写表），那条路径仍然被
     * [setLegacy] 的 `address.isBlank()` 分支挡住，只改内存不落表。
     */
    private fun currentAddress(): String = host?.address ?: ""

    /**
     * 旧全局 key `legacy_host` 的处置：**直接丢弃，不迁移**。
     *
     * 理由（刻意这么定，不是漏了）：旧 key 是「全局单布尔」，不带任何设备归属
     * 信息。把它迁移到某台设备名下等于凭空指定了一台机器，会把这个 bug 本身
     * （坚果上开了 Compat → Windows PC 也带着 Compat → PC 上一个字都打不出来）
     * 原样搬进新表。「不迁移」的代价只是第一台设备连上后要重新点一次 Compat，
     * 风险远小于串味。
     */
    private fun migrateLegacyGlobalFlag() {
        if (!prefs.contains("legacy_host")) return
        val old = prefs.getBoolean("legacy_host", false)
        prefs.edit().remove("legacy_host").apply()
        Log.d(TAG, "丢弃旧全局 legacy_host=$old（不迁移，理由见 migrateLegacyGlobalFlag）")
    }

    /**
     * 旧主机兼容开关：写**当前已连接主机**的条目，来源记 [source]。
     *
     * 没连主机时没有可归属的地址 —— 只改内存态并记日志，绝不往表里写：
     * 随便写一个地址会把这次改动错记到别的设备头上（另一条串味路径）。
     * Dart 侧对这个场景会给出「仅本次生效」的提示，两边语义一致。
     */
    private fun setLegacy(on: Boolean, source: String, result: MethodChannel.Result) {
        legacyHost = on
        legacySource = if (source == kSourceManual) kSourceManual else kSourceAuto
        val address = currentAddress()
        if (address.isBlank()) {
            Log.d(TAG, "setLegacy=$on source=$legacySource 无已连接主机，仅本次生效，不落表")
        } else {
            writeOverride(address, "legacy", on, legacySource)
        }
        emit()
        result.success(on)
    }

    /**
     * 清除一台设备的手动设置（B4）：删条目；当前主机若是它就同步复位成 Std
     * 并 emit（Dart 侧随后按档案重新匹配 —— 有档案回到档案值，没档案就是 Std）。
     * 返回是否真的删掉了条目。
     */
    private fun clearOverride(address: String): Boolean {
        val key = canonicalAddress(address)
        if (key.isEmpty()) return false
        val all = loadOverrides()
        val found = findOverrideKey(all, key)
        val isCurrent = key == canonicalAddress(currentAddress())
        if (found == null) {
            Log.d(TAG, "clearOverride $key 无条目")
            if (isCurrent) applyHostOverride(key) else emit()
            return false
        }
        all.remove(found)
        saveOverrides(all)
        Log.d(TAG, "clearOverride $key 已删除")
        if (isCurrent) applyHostOverride(key) else emit()
        return true
    }

    /** 写单个字段（Dart 侧手动改 nav / dpad 时用），来源固定 manual。 */
    private fun setOverrideField(address: String, field: String, value: String): Boolean {
        if (canonicalAddress(address).isEmpty()) return false
        return when (field) {
            // 只认 true / false（trim + 忽略大小写）。其它值一律拒绝、不写表 ——
            // 之前把任何非 "true" 都写成 false，等于「传个空串就记住了 Std」，
            // 上游传参错误会被悄悄固化成用户设置。返回 false 让调用方知道没记。
            "legacy" -> when (value.trim().lowercase(Locale.US)) {
                "true" -> writeOverride(address, "legacy", true, kSourceManual)
                "false" -> writeOverride(address, "legacy", false, kSourceManual)
                else -> {
                    Log.w(TAG, "setOverrideField legacy 拒绝非法值 '$value'（只接受 true/false）")
                    false
                }
            }
            "nav", "dpad" -> if (value.isBlank()) false
            else writeOverride(address, field, value.trim(), kSourceManual)
            else -> {
                Log.w(TAG, "setOverrideField 未知字段 '$field'")
                false
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun emit(message: String? = null) {
        mainHandler.post {
            sink?.success(
                mapOf(
                    "state" to stateName,
                    "device" to (host?.name ?: ""),
                    // 设备级记忆的主键：Dart 侧要靠它知道「这次改动属于哪台」。
                    "address" to (host?.address ?: ""),
                    "caps" to caps,
                    "num" to num,
                    "scroll" to scroll,
                    "legacy" to legacyHost,
                    // 兼容开关的来历：manual = 用户手动改过 / auto = 档案或默认。
                    "legacySource" to legacySource,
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
        // 同理，Compat 也不该跨会话残留：下次连上谁由那台设备的记忆说了算，
        // 没连上时按安全默认 Std。
        legacyHost = false
        legacySource = kSourceAuto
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

        /** 设备级配置记忆表：整张表一个 JSON key（便于「清除全部」）。 */
        const val kOverridesKey = "device_overrides"

        /** 记忆来源：机型档案匹配 / 安全默认。 */
        const val kSourceAuto = "auto"

        /** 记忆来源：用户手动改过（优先级高于档案）。 */
        const val kSourceManual = "manual"
    }
}
