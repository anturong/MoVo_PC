package com.movo.input

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothHidDevice
import android.bluetooth.BluetoothHidDeviceAppQosSettings
import android.bluetooth.BluetoothHidDeviceAppSdpSettings
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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
class BluetoothHidController private constructor(private val appContext: Context) {

    private var messenger: BinaryMessenger? = null
    private var method: MethodChannel? = null
    private var events: EventChannel? = null

    /** UI 前台时由 Activity 注入；服务场景为 null（服务不弹权限框、不跳设置页）。 */
    private var activity: MainActivity? = null

    private var sink: EventChannel.EventSink? = null
    private val TAG = "MoVoHid"
    private val prefs by lazy {
        appContext.getSharedPreferences("movo_bt_hid", Context.MODE_PRIVATE)
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val mainExecutor = Executor { cmd -> mainHandler.post(cmd) }

    private val adapter: BluetoothAdapter? = BluetoothAdapter.getDefaultAdapter()
    private var hid: BluetoothHidDevice? = null
    private var host: BluetoothDevice? = null
    /** 切换停发的限频日志时间戳（elapsedRealtime，ms）。 */
    private var lastSuppressLogAt = 0L
    private var pendingStart: MethodChannel.Result? = null

    /**
     * 在途的 start() 回执。
     *
     * ⚠️ MethodChannel.Result **只能回复一次**：实测（2026-11-15）`svc bluetooth
     * enable` 后系统会自动把 HID profile proxy 重连回原来的 ServiceListener，
     * onServiceConnected 被第二次调起，拿第一次 start() 的 Result 再 reply 就
     * `IllegalStateException: Reply already submitted` 直接崩进程 —— 表象是
     * 「蓝牙一开一关，App 就没了」。所以回执对象只允许消费一次（见
     * [profileListener]），重复回调一律走无回执的注册路径。
     */
    private var startResult: MethodChannel.Result? = null
    private var binding = false

    /**
     * 注册在途闸门：beginStart 置位，onAppStatusChanged 回调 / 注册被拒时清位。
     *
     * 真机日志抓到过并发三路同时 ensureStarted（服务 onCreate + watchdog 首轮
     * + Dart start），同一毫秒发两次 registerApp，第二次被系统以
     * "failed because another app is registered" 拒绝——其实是自己前一次注册
     * 还没落定。这个闸门让并发的后来者直接拿 "registering" 回执并跳过。
     */
    private var registerInFlight = false

    /**
     * 闸门看门狗：5s 内没收到任何注册回调（accepted=true 但系统迟迟不回调、
     * 或回调丢失）就强制复位，避免「只能杀进程」的永久卡死。
     */
    private val registerGateTimeout: Runnable = Runnable {
        if (registerInFlight) {
            Log.w(TAG, "register: 闸门超时强制复位（5s 未收到注册回调）")
            registerInFlight = false
        }
    }
    private var registered = false
    private var stateName = "idle"

    /**
     * 注册掉线自动恢复（实测故障链 2026-11-15，tag MoVoHid）：
     *   onAppStatusChanged registered=true → （几秒后）registered=false 掉线，
     *   随后所有 connect() 都 bonded=true registered=false ok=false 必然失败，
     *   唯一恢复手段是 force-stop 重拉 —— 用户视角 =「键盘忽然全失灵，只能杀 App」。
     *
     * 恢复策略：掉线后自动重注册，1s / 2s / 4s 退避共 3 次，每次写 MoVoHid 日志；
     * 重注册成功后自动回连最近宿主（hostHistory 第一位），不用用户手动挑。
     * profile proxy 也丢了（onServiceDisconnected）时整个重走 start 流程。
     */
    private var disposed = false
    private var recoverAttempt = 0
    private val recoverAction = Runnable { autoRecoverStep() }

    /**
     * 注册成功 ≠ 链路可用：宿主可能只是被系统「挂上」（virtual cable），
     * 但 HID connection state 仍是 0（真机实测：registered=true host=电视，
     * mInputDevices state=0，用户打字没有字符输出）。
     *
     * 重连窗口：注册成功 / 掉线恢复后 60 秒内按 2s→4s→8s→15s→30s 持续尝试
     * 连接最近宿主；一旦 connected 立即停止并取消所有定时器。宿主侧
     * 蓝牙栈恢复需要时间（电视休眠唤醒 / SDP 重新读取），单次 3s 太短。
     */
    private val connectRetryDelays = longArrayOf(2000, 4000, 8000, 15000, 30000)
    private var connectRetryIndex = 0

    /**
     * 重连链是否在运行（单实例守卫）。
     *
     * 真机日志抓到过同一毫秒打两条「启动 60s 持续重连」——onAppStatusChanged(true)
     * 与 ensureStarted() 会各调一次 startConnectRetry，导致两套定时器叠加、重复
     * connect。这里用显式 running 标记做单实例，停止时统一清。
     */
    private var connectRetryRunning = false

    /**
     * 显式写 `: Runnable`：lambda 体内调用 startConnectRetry/stopConnectRetry，
     * 而它们引用本字段自身，不标注类型时 Kotlin 推断会撞上递归问题
     * （Type checking has run into a recursive problem）。
     */
    private val connectRetryAction: Runnable = Runnable {
        if (!registered) {
            stopConnectRetry("未注册")
            return@Runnable
        }
        if (stateName == "connected") {
            stopConnectRetry("已连接")
            return@Runnable
        }
        val target = host?.address
            ?: prefs.getString("last_host", "")?.takeIf { it.isNotBlank() }
        if (target.isNullOrBlank()) {
            stopConnectRetry("无最近宿主可连")
            return@Runnable
        }
        Log.d(TAG, "connectRetry #${connectRetryIndex + 1}: 主动 connect $target")
        connectInternal(target)
        connectRetryIndex++
        if (connectRetryIndex < connectRetryDelays.size) {
            mainHandler.postDelayed(connectRetryAction, connectRetryDelays[connectRetryIndex])
        } else {
            stopConnectRetry("60s 窗口用尽仍未连上")
        }
    }

    /** 单实例启动：已在运行则跳过（真机日志「两条启动」的根因修复）。 */
    private fun startConnectRetry() {
        if (connectRetryRunning) {
            Log.d(TAG, "connectRetry: 已在运行（#${connectRetryIndex + 1}），跳过重复启动")
            return
        }
        connectRetryRunning = true
        connectRetryIndex = 0
        Log.d(TAG, "connectRetry: 启动 60s 持续重连（2s/4s/8s/15s/30s）")
        mainHandler.postDelayed(connectRetryAction, connectRetryDelays[0])
    }

    private fun stopConnectRetry(reason: String) {
        mainHandler.removeCallbacks(connectRetryAction)
        if (connectRetryRunning) Log.d(TAG, "connectRetry: 停止（$reason）")
        connectRetryRunning = false
        connectRetryIndex = 0
    }

    /** 巡检用只读视图。 */
    fun isRegistered(): Boolean = registered

    fun isConnected(): Boolean = stateName == "connected"

    /** 自动恢复里重走 start 流程用的哑 Result：成败都只写日志，不回 Dart。 */
    private val rebindResult = object : MethodChannel.Result {
        override fun success(result: Any?) {}
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            Log.w(TAG, "autoRecover 重绑定失败: $errorCode $errorMessage")
        }

        override fun notImplemented() {}
    }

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
    }

    /**
     * Activity 挂载：建通道、装 handler、回放当前状态。
     *
     * Activity 销毁只 [detach]，**不再 dispose**——HID 注册的持有者是进程级单例
     * （前台服务也在用），UI 退出/被划掉不能把注册带走。
     */
    fun attach(activity: MainActivity, messenger: BinaryMessenger) {
        this.activity = activity
        this.messenger = messenger
        val m = MethodChannel(messenger, "movo/bt_hid")
        val e = EventChannel(messenger, "movo/bt_hid_state")
        method = m
        events = e
        e.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
                emit()
            }

            override fun onCancel(arguments: Any?) {
                sink = null
            }
        })
        m.setMethodCallHandler { call, result ->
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
                    // Reconnect 按钮：未注册时原生先重注册再连（见 [reconnect]）。
                    "reconnect" -> reconnect(call.argument("address"), result)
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
                    // 常驻服务开关（设置页：「开机/更新后自动保持键盘可用」）。
                    "getKeepAlive" -> result.success(isKeepAliveEnabled())
                    "setKeepAlive" -> {
                        setKeepAlive(call.argument<Boolean>("on") == true)
                        result.success(isKeepAliveEnabled())
                    }
                    "openBluetoothSettings" -> {
                        appContext.startActivity(
                            Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("bt_error", e.message, null)
            }
        }
    }

    /** Activity 销毁：只拆通道，HID 注册继续由单例持有（服务在用）。 */
    fun detach() {
        activity = null
        method?.setMethodCallHandler(null)
        method = null
        events?.setStreamHandler(null)
        events = null
        sink = null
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

    /**
     * SDP 注册参数（只依赖 [descriptor]，终值一次构造）。
     * start / 自动恢复 / Reconnect 三条路径共用同一份，保证描述符只有一处定义。
     */
    private val sdpSettings = BluetoothHidDeviceAppSdpSettings(
        "MoVo Keyboard & Gamepad",
        "Bluetooth Keyboard",
        "MoVo",
        BluetoothHidDevice.SUBCLASS1_KEYBOARD,
        descriptor,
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
        appContext.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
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
        // 用户主动重新开始（退出软件 B 后再进）：清掉 dispose 留下的终止标记，
        // 自动恢复循环才能在本次会话里工作。
        disposed = false
        if (!hasPermissions()) {
            // 服务场景没有 Activity 可弹权限框：直接回错误，等用户打开 App 授权。
            val act = activity
            if (act == null) {
                result.error("permission", "需要先打开 App 授权蓝牙权限", null)
                return
            }
            pendingStart = result
            act.requestPermissions(requiredPermissions(), REQ_BT)
            return
        }
        beginStart(result)
    }

    // ---- 常驻服务（HidKeepAliveService） --------------------------------------

    /** 设置项：「开机/更新后自动保持键盘可用」，默认开。 */
    fun isKeepAliveEnabled(): Boolean = prefs.getBoolean(kKeepAliveKey, true)

    /**
     * 服务场景的「保证注册」：无 Dart 调用、无权限框，失败只记日志。
     *
     * 覆盖安装（MY_PACKAGE_REPLACED）与开机（BOOT_COMPLETED）后由服务调用，
     * 把 HID 注册和链路自动救回来——实测证据：覆盖安装会杀掉进程且系统不会
     * 重启它，这就是「装完 App 就失灵」的真因，也是本方法的根治点。
     */
    @SuppressLint("MissingPermission")
    fun ensureStarted() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        disposed = false
        if (adapter == null) {
            Log.d(TAG, "ensureStarted: 无蓝牙适配器，跳过")
            return
        }
        if (adapter?.isEnabled != true) {
            Log.d(TAG, "ensureStarted: 蓝牙未打开，跳过（打开后由自动恢复接手）")
            return
        }
        if (!hasPermissions()) {
            Log.d(TAG, "ensureStarted: 蓝牙权限缺失（服务无法弹权限框），等用户打开 App 授权")
            return
        }
        if (hid != null && registered) {
            Log.d(TAG, "ensureStarted: 已注册，启动 60s 重连窗口兜底")
            startConnectRetry()
            return
        }
        Log.d(TAG, "ensureStarted: 开始注册 HID（服务自恢复）")
        beginStart(rebindResult)
    }

    private fun setKeepAlive(on: Boolean) {
        prefs.edit().putBoolean(kKeepAliveKey, on).apply()
        Log.d(TAG, "keepAlive=$on")
        if (on) {
            HidKeepAliveService.ensureRunning(appContext)
        } else {
            // 关掉开关 = 回到旧行为：服务停掉，HID 只随 App 前台注册。
            appContext.stopService(Intent(appContext, HidKeepAliveService::class.java))
        }
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {        if (requestCode != REQ_BT) return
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
        if (registerInFlight) {
            // 并发重复启动（服务 + watchdog + Dart 同刻调用）：不重复注册。
            Log.d(TAG, "beginStart: 注册进行中，跳过重复启动")
            emit("正在注册 HID 设备")
            result.success("registering")
            return
        }
        // 已有 start 在途时不覆盖它的回执：给本次调用者一个进行中回执即可，
        // 两个 caller 各自的 Result 谁也不能回复两次。
        if (startResult == null) startResult = result else result.success("registering")
        registerInFlight = true
        binding = true
        stateName = "registering"
        emit("正在注册 HID 设备")
        // 闸门看门狗：注册回调丢失时 5s 后强制复位（见 registerGateTimeout 注释）。
        mainHandler.removeCallbacks(registerGateTimeout)
        mainHandler.postDelayed(registerGateTimeout, 5000)
        val ok = adapter?.getProfileProxy(appContext, profileListener, BluetoothProfile.HID_DEVICE) == true
        if (!ok) {
            registerInFlight = false
            binding = false
            stateName = "error"
            emit("getProfileProxy 失败")
            startResult?.error("no_profile", "本机不支持 Bluetooth HID Device 角色", null)
            startResult = null
        }
    }

    /**
     * HID Device profile 的 ServiceListener（**单例字段**）。
     *
     * 系统在蓝牙服务重启后会自动把 proxy 重连回「第一次注册时传的同一个
     * listener」，所以它必须是稳定字段，且 [onServiceConnected] 必须容忍被
     * 反复调起：回执只消费一次，其余次数静默重注册（配合自动恢复闭环）。
     */
    private val profileListener = object : BluetoothProfile.ServiceListener {
        override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
            // ⚠️ 第一行就无条件放闸：若此时 registered 已是 true（proxy 重连与
            // 注销回调时序竞争），下面的 registerApp 不会执行、也没有任何回调，
            // 闸门会永久卡 true → 之后所有 beginStart 只回 "registering"，
            // 用户只能杀进程。5s 超时看门狗是第二重兜底。
            registerInFlight = false
            mainHandler.removeCallbacks(registerGateTimeout)
            if (profile != BluetoothProfile.HID_DEVICE) return
            hid = proxy as BluetoothHidDevice
            binding = false
            val reply = startResult
            startResult = null // 只消费一次，防 Reply already submitted 崩溃
            if (!registered) registerApp(reply)
        }

        override fun onServiceDisconnected(profile: Int) {
            hid = null
            registered = false
            binding = false
            // proxy 没了 connect 也发不出去：停重连链，交给自动恢复（重注册成功后
            // onAppStatusChanged(true) 会重新启动 60s 重连窗口）。
            stopConnectRetry("proxy 丢失")
            // 服务断开 = 主机通道没了，三灯同断连路径一起归零。
            resetLeds()
            stateName = "idle"
            emit("HID profile 已断开")
            // proxy 没了同样进自动恢复：重走 start 流程（重绑定 + 注册）。
            startAutoRecover()
        }
    }

    @SuppressLint("MissingPermission")
    private fun registerApp(reply: MethodChannel.Result?) {
        val h = hid ?: return
        val settings = sdpSettings
        Log.d(TAG, "sdp name=${settings.name} subclass=0x${Integer.toHexString(BluetoothHidDevice.SUBCLASS1_KEYBOARD.toInt())} desc=${descriptor.size}B ${descriptor.joinToString("") { "%02x".format(it) }}")
        // SDP 里的产品名 = PC「设备和打印机」/「游戏控制器」里显示的名字。
        // 这里必须带 Gamepad 字样：描述符已经注册了四集合（含 Report 4 手柄），
        // 只叫 "MoVo Keyboard" 会让用户在游戏控制器列表里认不出这块手柄。
        // compileSdk 36 的 stub 只暴露带 Executor 的 5 参数签名（API 33+）。
        // API 28-32 的运行时只有旧的 4 参数签名，反射兜底以免 NoSuchMethodError。
        val accepted = doRegisterApp(h, settings)
        Log.d(TAG, "registerApp accepted=$accepted")
        // 状态机（拒绝路径的刻意约定，别改回「先 unregisterApp 再同步重试」）：
        //   accepted=true  → 等 onAppStatusChanged(true) 回调确认，正常路径才允许
        //                    后续 unregister/disconnect 等操作；
        //   accepted=false → **不发 unregisterApp**。实测这条路径会打出
        //                    "unregisterApp sent after reject"，把系统侧的注册状态
        //                    搅乱（下一次注册反而被阻塞）。改为交给 autoRecover 的
        //                    1s/2s/4s 退避重试，成功与否由回调说话。
        if (!accepted) {
            // 拒绝即结束本轮在途注册，让 autoRecover 能按退避继续试。
            registerInFlight = false
            mainHandler.removeCallbacks(registerGateTimeout)
            stateName = "error"
            emit("registerApp 被拒绝，稍后自动重试")
            reply?.error("register_failed", "registerApp 返回 false", null)
            startAutoRecover()
        } else {
            reply?.success("registering")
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
            val wasRecovering = recoverAttempt > 0
            registered = isRegistered
            // 回调落地 = 注册流程结束，放开在途闸门（成功/失败都由这次回调收口）。
            registerInFlight = false
            mainHandler.removeCallbacks(registerGateTimeout)
            binding = false
            if (pluggedDevice != null) host = pluggedDevice
            // 注销 = 已经没有宿主能给我们回 LED 了，三灯必须归零，
            // 否则顶栏会一直挂着上一个主机的假状态。
            if (!isRegistered) resetLeds()
            stateName = if (isRegistered) "registered" else "idle"
            // 注册掉线（true → false）：启动自动重注册循环；恢复注册则停循环。
            // 老行为是干等用户 force-stop，实测故障链见类头 autoRecover 注释。
            if (isRegistered) stopAutoRecover(true) else startAutoRecover()
            // 系统把主机挂了上来（冷启动 / 后台重连）：也要按地址恢复设备级配置，
            // 不能只依赖 connect() 那条路径 —— 那时 Dart 可能还没起来。
            if (pluggedDevice != null) applyHostOverride(pluggedDevice.address)
            emit(if (isRegistered) "已注册，等待主机连接" else "已注销")
            // 自动恢复刚把注册救回来、但系统没把宿主挂上来（pluggedDevice=null）：
            // 自动回连最近宿主，不用用户手动挑。
            if (isRegistered && wasRecovering && pluggedDevice == null) autoConnectLastHost()
            // 通用兜底：注册成功即启动 60s 持续重连窗口（connected 时自动停）。
            if (isRegistered) startConnectRetry() else stopConnectRetry("未注册")
        }

        override fun onConnectionStateChanged(device: BluetoothDevice, state: Int) {
            when (state) {
                BluetoothProfile.STATE_CONNECTED -> {
                    host = device
                    stateName = "connected"
                    // 已连上：撤销「60s 持续重连」窗口。
                    stopConnectRetry("已连接")
                    // 主机发起的连接（不是我们点 Reconnect）同样恢复该设备的配置。
                    applyHostOverride(device.address)
                    emit("已连接")
                }
                BluetoothProfile.STATE_DISCONNECTED -> {
                    // 断连必须复位三灯：LED 状态只由主机回传，主机走了就作废。
                    // 真机现象：拔掉/断连后顶栏 SCR 仍亮绿（截图证据），属假状态。
                    resetLeds()
                    stateName = "registered"
                    // 掉线后重开 60s 重连窗口：不靠用户手点。
                    if (registered) startConnectRetry()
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
        // 切换停发（1.29.4 小项）：connect() 会先把 host 指向新设备，但 HID 链路
        // 未必已建立（Windows 类宿主尤其如此，实测切换瞬间 200 条被拒刷屏）。
        // 报文只发给协议栈确认 CONNECTED 的设备；未就绪时拦截并限频记日志
        // （1s 一次防刷屏）。Dart 侧收到 false 只显示「报文未送出」，无副作用。
        val connState = try {
            h.getConnectionState(dev)
        } catch (e: Exception) {
            BluetoothProfile.STATE_DISCONNECTED
        }
        if (connState != BluetoothProfile.STATE_CONNECTED) {
            val now = SystemClock.elapsedRealtime()
            if (now - lastSuppressLogAt > 1000L) {
                lastSuppressLogAt = now
                Log.d(TAG, "sendReport 抑制：${dev.address} state=$connState（切换/重连中，未 CONNECTED 不发）")
            }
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
        result.success(connectInternal(address))
    }

    /**
     * 连接一台已配对主机（connect 与自动恢复共用的内部实现）。
     * 有的 OEM/系统版本 getBondedDevices() 只吐一部分（这台 OPPO 只返回 2 台，
     * 卧室的坚果不在里面），所以配不到的地址再用 getRemoteDevice 兜底。
     */
    @SuppressLint("MissingPermission")
    private fun connectInternal(address: String): Boolean {
        val bonded = adapter?.bondedDevices?.firstOrNull { it.address.equals(address, true) }
        val dev = bonded ?: try {
            adapter?.getRemoteDevice(address)
        } catch (e: Exception) {
            Log.w(TAG, "getRemoteDevice 失败 $address", e)
            null
        }
        if (dev == null) return false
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
        return ok
    }

    private fun lastHost(result: MethodChannel.Result) {
        result.success(prefs.getString("last_host", "") ?: "")
    }

    // ---- 注册掉线自动恢复 ------------------------------------------------------
    //
    // 实测故障链（2026-11-15）：注册掉线后 App 内所有重连只调 connect()，
    // 未注册时 connect 必然 ok=false，用户只能 force-stop。这里三件事：
    //   1. 掉线自动重注册（1s / 2s / 4s 退避，3 次，每次写 MoVoHid 日志）；
    //   2. 恢复成功后自动回连最近宿主（hostHistory 第一位）；
    //   3. Reconnect 按钮先重注册再连（见 [reconnect]）。

    private fun startAutoRecover() {
        if (disposed) return
        if (recoverAttempt > 0) return // 恢复循环已在跑，别叠加
        recoverAttempt = 1
        Log.d(TAG, "autoRecover: 注册掉线，启动自动重注册（1s/2s/4s 共 3 次）")
        emit("注册掉线，自动重试注册中")
        mainHandler.postDelayed(recoverAction, 1000)
    }

    private fun stopAutoRecover(recovered: Boolean) {
        mainHandler.removeCallbacks(recoverAction)
        if (recoverAttempt == 0) return
        if (recovered) {
            Log.d(TAG, "autoRecover: 已恢复（第 $recoverAttempt 次尝试后）")
        } else {
            Log.w(TAG, "autoRecover: 3 次重注册均失败，放弃（可点 Reconnect 手动恢复）")
        }
        recoverAttempt = 0
    }

    /** 恢复循环的单步：优先重注册；proxy 没了就重走 start 流程（重绑定）。 */
    @SuppressLint("MissingPermission")
    private fun autoRecoverStep() {
        if (registered) {
            stopAutoRecover(true)
            return
        }
        val attempt = recoverAttempt
        if (attempt < 1 || attempt > 3) {
            stopAutoRecover(false)
            return
        }
        if (hid == null) {
            if (adapter?.isEnabled == true && hasPermissions()) {
                Log.d(TAG, "autoRecover #$attempt: profile proxy 丢失，重绑定")
                beginStart(rebindResult)
            } else {
                Log.d(TAG, "autoRecover #$attempt: 蓝牙关闭或缺权限，本轮跳过")
            }
        } else {
            val h = hid!!
            Log.d(TAG, "autoRecover #$attempt: 重注册 registerApp")
            try {
                h.unregisterApp()
            } catch (e: Exception) {
                Log.w(TAG, "autoRecover unregisterApp: ${e.message}")
            }
            val accepted = try {
                doRegisterApp(h, sdpSettings)
            } catch (e: Exception) {
                Log.w(TAG, "autoRecover registerApp 异常: ${e.message}")
                false
            }
            Log.d(TAG, "autoRecover #$attempt registerApp accepted=$accepted")
        }
        // 无论本次同步结果如何都排下一次：注册成功与否由 onAppStatusChanged 回调
        // 决定（registered=true → stopAutoRecover(true)），这里只把重试链排满。
        if (attempt >= 3) {
            stopAutoRecover(false)
            return
        }
        recoverAttempt = attempt + 1
        val delay = if (attempt == 1) 2000L else 4000L
        mainHandler.postDelayed(recoverAction, delay)
    }

    /**
     * 自动恢复成功后的宿主回连：当前 host 仍在 → 连它；否则取 hostHistory
     * 第一位（最近连成功的排最前，见 [bumpHistory]），再不行退到 last_host。
     */
    @SuppressLint("MissingPermission")
    private fun autoConnectLastHost() {
        val history = (prefs.getString("host_history", "") ?: "")
            .split(',')
            .map { it.trim() }
            .filter { it.isNotEmpty() }
        val target = host?.address
            ?: history.firstOrNull()
            ?: prefs.getString("last_host", "")?.takeIf { it.isNotBlank() }
        if (target.isNullOrBlank()) {
            Log.d(TAG, "autoRecover: 无最近宿主可回连")
            return
        }
        Log.d(TAG, "autoRecover: 回连最近宿主 $target")
        connectInternal(target)
    }

    /**
     * Reconnect 按钮（蓝牙页顶栏）：先保证注册有效再 connect。
     *
     * 实测故障链：注册掉线后裸 connect() 必然 ok=false，这个按钮变成无效按钮。
     * 未注册时先同步重注册一次（unregisterApp + registerApp）；注册不进去就
     * 转入自动恢复循环兜底，恢复成功后 [autoConnectLastHost] 会自动回连。
     */
    @SuppressLint("MissingPermission")
    private fun reconnect(address: String?, result: MethodChannel.Result) {
        if (address.isNullOrBlank()) {
            result.success(false)
            return
        }
        if (hid == null) {
            Log.d(TAG, "reconnect: profile proxy 丢失，转入自动恢复后回连最近宿主")
            startAutoRecover()
            result.success(false)
            return
        }
        if (!registered) {
            val h = hid!!
            Log.d(TAG, "reconnect: 未注册，先重注册再连")
            try {
                h.unregisterApp()
            } catch (e: Exception) {
                Log.w(TAG, "reconnect unregisterApp: ${e.message}")
            }
            val accepted = try {
                doRegisterApp(h, sdpSettings)
            } catch (e: Exception) {
                Log.w(TAG, "reconnect registerApp 异常: ${e.message}")
                false
            }
            Log.d(TAG, "reconnect registerApp accepted=$accepted")
            if (!accepted) {
                startAutoRecover()
                result.success(false)
                return
            }
        }
        result.success(connectInternal(address))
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
        // 用户主动退出软件 B：终止标记必须先于 unregisterApp 设置 ——
        // 注销会触发 onAppStatusChanged(false)，没有这个标记自动恢复会把它
        // 当成掉线又给注册回去，退出变成打不死。
        disposed = true
        registerInFlight = false
        mainHandler.removeCallbacks(registerGateTimeout)
        stopAutoRecover(false)
        stopConnectRetry("dispose")
        // 用户退出软件 B：常驻服务一并停掉，否则服务会立刻把注册救回来，
        // 退出变成打不死。
        try {
            appContext.stopService(Intent(appContext, HidKeepAliveService::class.java))
        } catch (_: Exception) {
        }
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

    companion object {
        const val REQ_BT = 0x4D58

        /**
         * 进程级单例：MainActivity（UI 通道）与 HidKeepAliveService（常驻持有者）
         * **必须共用同一个实例**——两个实例会各自 registerApp，第二个必被拒，
         * 且注册状态互相覆盖。
         */
        @Volatile
        private var instance: BluetoothHidController? = null

        fun get(context: Context): BluetoothHidController =
            instance ?: synchronized(this) {
                instance
                    ?: BluetoothHidController(context.applicationContext)
                        .also { instance = it }
            }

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

        /** 设置项：开机/更新后自动保持键盘可用（默认开，Kotlin 侧唯一权威）。 */
        const val kKeepAliveKey = "keep_alive"
    }
}
