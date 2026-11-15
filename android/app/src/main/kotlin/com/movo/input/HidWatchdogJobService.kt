package com.movo.input

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.util.Log

/**
 * 15 分钟定时巡检（best-effort 第二层兜底）。
 *
 * 为什么需要：ColorOS 覆盖安装实测**不投递** MY_PACKAGE_REPLACED、PACKAGE_ADDED
 * 也不给第三方静态接收器（见 PackageReplacedReceiver / MoVoApp 注释），广播
 * 这一层在本 ROM 上不可靠。JobScheduler + setPersisted(true) 是唯一不依赖用户
 * 操作的第二层兜底：系统会周期唤醒进程做检查。
 *
 * 诚实声明：ColorOS 的省电/自启动策略**可能延迟或直接拦截** JobScheduler 的
 * 周期性执行，这里只能如实把「排定结果 / 实际执行」写进日志，绝不假装成功。
 */
class HidWatchdogJobService : JobService() {

    override fun onStartJob(params: JobParameters?): Boolean {
        val core = BluetoothHidController.get(this)
        val serviceRunning = HidKeepAliveService.running
        val registered = core.isRegistered()
        val connected = core.isConnected()
        Log.d(
            TAG,
            "watchdog: 15min 巡检执行 service=$serviceRunning registered=$registered connected=$connected",
        )
        // 不满足就补：服务没跑 → 拉起；服务在跑 → ensureStarted 内部按注册状态
        // 决定「重新注册」还是「只启动 60s 重连窗口」。
        if (!serviceRunning) HidKeepAliveService.ensureRunning(this)
        core.ensureStarted()
        // 同步完成，不需要系统重排（周期任务自己会再来）。
        return false
    }

    override fun onStopJob(params: JobParameters?): Boolean {
        Log.d(TAG, "watchdog: 巡检被系统打断（将重新排定）")
        return true
    }

    companion object {
        private const val TAG = "MoVoHid"
        private const val JOB_ID = 0x4D5A
        private const val PERIOD_MS = 15 * 60 * 1000L

        /** 幂等排定周期巡检（已存在同 ID 任务时跳过，避免反复重建）。 */
        fun schedule(context: Context) {
            val ctx = context.applicationContext
            val js = ctx.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler
            if (js == null) {
                Log.w(TAG, "watchdog: 无 JobScheduler，跳过")
                return
            }
            if (js.getPendingJob(JOB_ID) != null) {
                Log.d(TAG, "watchdog: 周期巡检已排定，跳过重复排定")
                return
            }
            val job = JobInfo.Builder(
                JOB_ID,
                ComponentName(ctx, HidWatchdogJobService::class.java),
            )
                .setPeriodic(PERIOD_MS)
                .setPersisted(true) // 跨重启保留（需 RECEIVE_BOOT_COMPLETED，已在清单声明）
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_NONE)
                .build()
            val result = try {
                js.schedule(job)
            } catch (e: Exception) {
                Log.w(TAG, "watchdog: 排定异常 ${e.message}")
                JobScheduler.RESULT_FAILURE
            }
            // result=RESULT_SUCCESS(1) 才算排定成功；失败多为 ROM 拦截持久化任务。
            Log.d(TAG, "watchdog: 排定 15min 巡检 result=$result（1=成功，0=被拒/RON 拦截）")
        }
    }
}
