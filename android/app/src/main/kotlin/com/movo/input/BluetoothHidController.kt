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
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/**
 * 软件 B：手机当电视的蓝牙键盘 / 触控板。
 *
 * 与软件 A（MoVo PC 的 WS / 端口 / PC 服务）完全无关。
 * 注册三个顶层集合：键盘 Report 1 + Consumer Control Report 2 + 鼠标 Report 3。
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

    init {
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

    private val descriptor: ByteArray = hidBytes(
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
        // Consumer Control
        0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01,
        0x85, 0x02,
        0x15, 0x00, 0x26, 0xFF, 0x03,
        0x19, 0x00, 0x2A, 0xFF, 0x03,
        0x75, 0x10, 0x95, 0x01, 0x81, 0x00,
        0xC0,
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
            "MoVo Keyboard",
            "Bluetooth Keyboard",
            "MoVo",
            BluetoothHidDevice.SUBCLASS1_KEYBOARD,
            descriptor,
        )
        // compileSdk 36 的 stub 只暴露带 Executor 的 5 参数签名（API 33+）。
        // API 28-32 的运行时只有旧的 4 参数签名，反射兜底以免 NoSuchMethodError。
        val accepted: Boolean = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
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
                false
            }
        }
        if (!accepted) {
            stateName = "error"
            emit("registerApp 被拒绝")
            result.error("register_failed", "registerApp 返回 false", null)
        } else {
            result.success("registering")
        }
    }

    // ---- 回调 -----------------------------------------------------------------
    private val callback = object : BluetoothHidDevice.Callback() {
        @SuppressLint("MissingPermission")
        override fun onAppStatusChanged(pluggedDevice: BluetoothDevice?, isRegistered: Boolean) {
            registered = isRegistered
            binding = false
            if (pluggedDevice != null) host = pluggedDevice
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
            stateName = "registered"
            emit("主机虚拟拔线")
        }
    }

    private fun parseLed(data: ByteArray?) {
        if (data == null || data.isEmpty()) return
        val byte = if (data.size > 1 && data[0] == 1.toByte()) data[1].toInt() else data[0].toInt()
        num = (byte and 0x01) != 0
        caps = (byte and 0x02) != 0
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
        val ok = try {
            h.sendReport(dev, id, payload)
        } catch (e: Exception) {
            false
        }
        result.success(ok)
    }

    @SuppressLint("MissingPermission")
    private fun pairedDevices(result: MethodChannel.Result) {
        val list = adapter?.bondedDevices
            ?.map { mapOf("name" to (it.name ?: "未知设备"), "address" to it.address) }
            ?: emptyList()
        result.success(list)
    }

    @SuppressLint("MissingPermission")
    private fun connect(address: String?, result: MethodChannel.Result) {
        val dev = adapter?.bondedDevices?.firstOrNull { it.address == address }
        if (dev == null) {
            result.success(false)
            return
        }
        host = dev
        stateName = "connecting"
        emit("连接中")
        result.success(hid?.connect(dev) == true)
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
        stateName = "idle"
    }

    private companion object {
        const val REQ_BT = 0x4D58
    }
}
