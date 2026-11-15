package com.movo.input

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * 覆盖安装 / 开机广播 → 拉起 HID 常驻服务。
 *
 * - `MY_PACKAGE_REPLACED`：同签名覆盖安装（adb install -r / 应用商店更新）后，
 *   系统杀掉旧进程且**不会重启 App**，这是「每次更新后键盘失灵」的真因
 *   （2026-11-15 真机实测：装完 logcat -s MoVoHid 完全为空）。这个广播是
 *   系统在包替换完成后发给自己的，属于前台服务启动限制的豁免场景。
 * - `BOOT_COMPLETED`：开机后自动恢复（设置项「开机/更新后自动保持键盘可用」）。
 *
 * 两个动作都只做一件事：[HidKeepAliveService.ensureRunning]，开关关闭时它自己
 * 会直接返回（回到旧行为）。
 */
class PackageReplacedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        when (action) {
            // 标准 ROM 的覆盖安装广播（ColorOS 实测不发，见类注释）
            Intent.ACTION_MY_PACKAGE_REPLACED,
            // 开机自启（设置项「开机/更新后自动保持键盘可用」）
            Intent.ACTION_BOOT_COMPLETED,
            -> Unit

            // ColorOS / 部分 ROM 覆盖安装走的是「先移除再添加」的广播组合，
            // 只会收到 PACKAGE_ADDED / PACKAGE_REPLACED（带 data=package:<pkg>）。
            // 必须自己比对包名，否则别的 App 安装也会把我们的服务拉起来。
            Intent.ACTION_PACKAGE_ADDED,
            Intent.ACTION_PACKAGE_REPLACED,
            -> {
                val pkg = intent?.data?.schemeSpecificPart ?: return
                if (pkg != context.packageName) return
            }

            else -> return
        }
        Log.d("MoVoHid", "收到 $action（pkg=${context.packageName}），拉起 HID 常驻服务恢复键盘")
        HidKeepAliveService.ensureRunning(context)
    }
}
