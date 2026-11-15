package com.movo.input

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * HID 常驻前台服务：把「谁持有 HID 注册」从 UI 迁到进程级常驻组件。
 *
 * 为什么必须这么做（2026-11-15 真机实测证据，推翻「宿主 SDP 缓存」假设）：
 *  - 手机主动 connect 就能连上电视，**电视根本不需要删配对**；
 *  - 同签名 `adb install -r` 覆盖安装会杀掉 App 进程，且系统不会重启它 →
 *    Dart 侧 start() 再也不会被调用，HID 注册丢失、电视回到 state=0；
 *  - 从最近任务划掉 App 同理。
 * 常驻服务 + MY_PACKAGE_REPLACED 广播把这两个场景都兜住，用户零操作。
 *
 * 职责边界：服务只负责「保活 + 注册 + 重连」；报文发送仍由 Activity 通道直连
 * 进程级单例（[BluetoothHidController.get]），两个入口共用同一注册持有者
 * （双实例会双注册，第二个必被系统拒）。
 */
class HidKeepAliveService : Service() {

    override fun onCreate() {
        super.onCreate()
        createChannel()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIF_ID,
                    buildNotification(),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
                )
            } else {
                startForeground(NOTIF_ID, buildNotification())
            }
        } catch (e: Exception) {
            // startForeground 失败必须立刻停服务：Android 8+ 由
            // startForegroundService 拉起后 5s 内没真正前台化会被系统判
            // RemoteServiceException / ANR 崩进程。catch 掉还继续跑是自找崩溃，
            // 这里如实记日志并 stopSelf，交给 START_STICKY / 广播重新拉起。
            Log.w(TAG, "startForeground 失败，停止服务（5s 内未前台化会崩进程）：${e.message}")
            running = false
            stopSelf()
            return
        }
        running = true
        Log.d(TAG, "HidKeepAliveService onCreate")
        BluetoothHidController.get(this).ensureStarted()
        // 服务每次都确保巡检任务在册（进程被杀后周期任务可能已被系统清掉）。
        HidWatchdogJobService.schedule(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Log.d(TAG, "HidKeepAliveService onStartCommand action=${intent?.action}")
        BluetoothHidController.get(this).ensureStarted()
        // START_STICKY：被系统回收后由系统重建；用户主动 force-stop 时不救（系统语义）。
        return START_STICKY
    }

    override fun onDestroy() {
        running = false
        // 注意：这里**不能** dispose 单例——开关关闭只停服务，App 内会话还要继续用；
        // 真正退出软件 B 由 Dart 侧 stop() → dispose() 负责。
        Log.d(TAG, "HidKeepAliveService onDestroy（系统回收或用户关闭开关）")
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            CHANNEL_ID,
            "键盘常驻",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "保持手机作为电视 / 电脑的蓝牙键盘可用"
            setShowBadge(false)
        }
        nm.createNotificationChannel(ch)
    }

    private fun buildNotification(): Notification {
        val open = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pi = PendingIntent.getActivity(
            this,
            0,
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("MoVo 键盘运行中")
            .setContentText("点按回到 App；设置里关掉「保持键盘可用」可停止")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(pi)
            .setOngoing(true)
            .setPriority(Notification.PRIORITY_LOW)
            .build()
    }

    companion object {
        private const val TAG = "MoVoHid"
        private const val CHANNEL_ID = "movo_hid_keepalive"
        private const val NOTIF_ID = 0x4D59

        @Volatile
        var running = false

        /**
         * 幂等拉起常驻服务；设置里关掉「保持键盘可用」时直接返回（回到旧行为：
         * HID 只随 App 前台注册）。广播接收器与设置开关都走这里。
         */
        fun ensureRunning(context: Context) {
            val ctx = context.applicationContext
            if (!BluetoothHidController.get(ctx).isKeepAliveEnabled()) {
                Log.d(TAG, "keepAlive 已关闭，不拉起常驻服务")
                return
            }
            val i = Intent(ctx, HidKeepAliveService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(i)
                } else {
                    ctx.startService(i)
                }
            } catch (e: Exception) {
                Log.w(TAG, "拉起常驻服务失败: ${e.message}")
            }
        }
    }
}
