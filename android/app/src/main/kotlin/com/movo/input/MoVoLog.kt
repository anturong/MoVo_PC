package com.movo.input

import android.content.Context
import android.os.Build
import android.util.Log
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

/**
 * 全 App 统一运行日志：同时写 logcat 和应用私有目录的按天文件。
 *
 * 设计目标（2026-11-20）：
 * - **全面**：所有兼容层/关键流程都经此记录，机型差异出问题能还原现场，
 *   不必为每种 ROM 买机器复现。
 * - **10 天滚动**：按天分片 `movo-YYYY-MM-DD.log`，每次 [init] 与首次写入时
 *   清理 10 天前的分片，磁盘占用恒定。
 * - **绝不拖垮主流程**：任何写盘异常一律吞掉（catch），日志失败不影响功能；
 *   写操作顺序同步、串行，保证多行不交错（单次 write 是 append+flush）。
 *
 * 文件位置：`filesDir/runtime_logs/`，应用私有、无需任何权限，
 * adb 可用 `run-as com.movo.input` 或直接 Debug 页导出读取。
 */
object MoVoLog {
    private const val TAG = "MoVoLog"
    private const val RETAIN_DAYS = 10
    private const val MAX_FILE_BYTES = 8L * 1024 * 1024 // 单文件上限 8MB，防极端刷屏
    private const val MAX_LINE_TO_LOGCAT = 900 // logcat 单行截断（部分 ROM 超长抛异常）

    private var dir: File? = null
    private val dayFmt = SimpleDateFormat("yyyy-MM-dd", Locale.US)
    private val timeFmt = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US)
    private val fileLock = Any()
    private val lastCleanupDay = AtomicLong(-1)

    /** 在 Application.onCreate 调用一次，绑定目录并清理旧日志、写启动头。 */
    @JvmStatic
    fun init(context: Context) {
        try {
            val d = File(context.filesDir, "runtime_logs")
            if (!d.exists()) d.mkdirs()
            dir = d
            cleanupOld()
            header(context)
        } catch (e: Exception) {
            Log.w(TAG, "init failed: ${e.message}")
        }
    }

    fun d(tag: String, msg: String) = write("D", tag, msg, null)
    fun i(tag: String, msg: String) = write("I", tag, msg, null)
    fun w(tag: String, msg: String) = write("W", tag, msg, null)
    fun w(tag: String, msg: String, throwable: Throwable) = write("W", tag, msg, throwable)
    fun e(tag: String, msg: String) = write("E", tag, msg, null)
    fun e(tag: String, msg: String, throwable: Throwable) = write("E", tag, msg, throwable)

    /** Dart 侧经 movo/log 通道写入：level = D/I/W/E。 */
    fun fromDart(level: String, tag: String, msg: String) = write(level, tag, msg, null)

    private fun write(level: String, tag: String, msg: String, throwable: Throwable?) {
        // logcat 镜像（保持原有 logcat 排障路径可用）
        try {
            val clipped = if (msg.length > MAX_LINE_TO_LOGCAT) msg.take(MAX_LINE_TO_LOGCAT) + "…" else msg
            when (level) {
                "E" -> if (throwable != null) Log.e(tag, clipped, throwable) else Log.e(tag, clipped)
                "W" -> Log.w(tag, clipped)
                "I" -> Log.i(tag, clipped)
                else -> Log.d(tag, clipped)
            }
        } catch (_: Exception) {
        }

        val d = dir ?: return
        val line = buildString {
            append(timeFmt.format(java.util.Date()))
            append(" ").append(level).append("/").append(tag).append(" ")
            append(msg.replace('\n', ' ').replace('\r', ' '))
            if (throwable != null) {
                append(" | ").append(throwable.javaClass.name).append(": ").append(throwable.message)
            }
            append('\n')
        }
        synchronized(fileLock) {
            try {
                maybeCleanup()
                val f = File(d, "movo-${dayFmt.format(java.util.Date())}.log")
                if (f.exists() && f.length() > MAX_FILE_BYTES) {
                    // 超大时改名备份，避免单文件无限增长（一天内极端刷屏时）
                    f.renameTo(File(d, "movo-${dayFmt.format(java.util.Date())}-${System.currentTimeMillis()}.bak"))
                }
                f.appendText(line)
                if (throwable != null) {
                    // 堆栈单独写，便于定位（不影响主行格式）
                    val sw = java.io.StringWriter()
                    val pw = java.io.PrintWriter(sw)
                    throwable.printStackTrace(pw)
                    f.appendText(sw.toString() + "\n")
                }
            } catch (_: Exception) {
            }
        }
    }

    /** 返回最近若干行（跨天按时间正序），供 Debug 页/导出使用。 */
    fun read(maxLines: Int = 2000): String {
        val d = dir ?: return "(日志目录未初始化)"
        return synchronized(fileLock) {
            try {
                maybeCleanup()
                val files = d.listFiles { f -> f.name.matches(Regex("movo-\\d{4}-\\d{2}-\\d{2}\\.log")) }
                    ?.sortedBy { it.name } ?: emptyList()
                val out = ArrayDeque<String>()
                for (f in files) {
                    f.forEachLine { line ->
                        out.addLast(line)
                        if (out.size > maxLines) out.removeFirst()
                    }
                }
                if (out.isEmpty()) "(暂无落盘日志)" else out.joinToString("\n")
            } catch (e: Exception) {
                "(读取失败: ${e.message})"
            }
        }
    }

    /** 清空所有落盘分片（Debug 页「清除」用；内存日志由 Dart 侧自行清）。 */
    fun clear() {
        val d = dir ?: return
        synchronized(fileLock) {
            try {
                d.listFiles { f -> f.name.startsWith("movo-") }?.forEach { it.delete() }
            } catch (_: Exception) {
            }
        }
    }

    /** 导出为单个文本文件，返回绝对路径（调用方用 FileProvider 分享）。 */
    fun exportPath(): String? {
        val d = dir ?: return null
        val text = read(Int.MAX_VALUE)
        return synchronized(fileLock) {
            try {
                val f = File(d, "movo-export.txt")
                f.writeText(text)
                f.absolutePath
            } catch (_: Exception) {
                null
            }
        }
    }

    private fun header(context: Context) {
        val abi = try {
            Build.SUPPORTED_ABIS.joinToString(",")
        } catch (_: Exception) {
            "?"
        }
        val pinfo = try {
            @Suppress("DEPRECATION")
            context.packageManager.getPackageInfo(context.packageName, 0).versionName
        } catch (_: Exception) {
            "?"
        }
        write(
            "I", TAG,
            "=== APP START v=$pinfo brand=${Build.BRAND} model=${Build.MODEL} " +
                "device=${Build.DEVICE} sdk=${Build.VERSION.SDK_INT} rel=${Build.VERSION.RELEASE} abi=$abi ===",
            null
        )
    }

    private fun maybeCleanup() {
        val today = dayFmt.format(java.util.Date())
        val todayNum = today.replace("-", "").toLongOrNull() ?: return
        if (lastCleanupDay.getAndSet(todayNum) != todayNum) cleanupOld()
    }

    private fun cleanupOld() {
        val d = dir ?: return
        val cutoff = dayFmt.format(java.util.Date(System.currentTimeMillis() - RETAIN_DAYS * 86400_000L))
        try {
            d.listFiles { f -> f.name.startsWith("movo-") }?.forEach { f ->
                // 文件名形如 movo-YYYY-MM-DD.log / .bak / movo-export.txt
                val day = f.name.removePrefix("movo-").take(10)
                if (day.matches(Regex("\\d{4}-\\d{2}-\\d{2}")) && day < cutoff) {
                    f.delete()
                }
            }
        } catch (_: Exception) {
        }
    }
}
