package com.movo.input

import android.app.Application
import android.util.Log

/**
 * 进程入口：兜底拉起 HID 常驻服务。
 *
 * 为什么需要这一层：ColorOS 覆盖安装实测（2026-11-15）**既不发
 * MY_PACKAGE_REPLACED，也不把 PACKAGE_ADDED 投递给第三方 App 的静态接收器**
 * （系统日志里只剩系统应用收到），所以广播路径在本 ROM 上指望不上。
 * Application.onCreate 是「只要进程因为任何原因起来」就必执行的唯一点：
 * 用户打开 App、系统恢复任务、服务被 START_STICKY 重建——都会走到这里，
 * 从而把服务拉起来、把注册救回来。
 */
class MoVoApp : Application() {
    override fun onCreate() {
        super.onCreate()
        // 2142：落盘运行日志先初始化（10 天滚动），后续所有关键路径经 MoVoLog 记录。
        MoVoLog.init(this)
        Log.d("MoVoHid", "MoVoApp.onCreate，兜底检查 HID 常驻服务")
        try {
            HidKeepAliveService.ensureRunning(this)
        } catch (e: Exception) {
            Log.w("MoVoHid", "MoVoApp 拉起常驻服务失败: ${e.message}")
        }
        // 第二层兜底：15 分钟定时巡检（广播在本 ROM 不可靠，见 HidWatchdogJobService 注释）。
        HidWatchdogJobService.schedule(this)
    }
}
