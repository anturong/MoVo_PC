package com.movo.input

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.MediaStore
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingSpeech: MethodChannel.Result? = null
    private var pendingMedia: MethodChannel.Result? = null
    private var pendingLocale: String? = null
    private var recognizer: SpeechRecognizer? = null
    private var btHid: BluetoothHidController? = null
    private var keySound: KeySoundPlayer? = null

    /**
     * 现场直达：`adb shell am start ... --es route /bt` 直接进键盘页。
     *
     * Flutter 的 MaterialApp 会把这里返回的值当作 initialRoute，
     * 所以 `-n com.movo.input/.MainActivity --es route /bt` 才真的生效
     * （之前 README 里写了这条命令，但没实现，实际只会落在首页）。
     */
    override fun getInitialRoute(): String? =
        intent?.getStringExtra("route") ?: super.getInitialRoute()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "movo/speech")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "recognize" -> launchRecognizer(call.argument("locale"), result)
                    else -> result.notImplemented()
                }
            }
        // 强震动通道：MacroDeck 按键按下用它替代系统 mediumImpact（后者太轻）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "movo/haptics")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "strong" -> {
                        val ms = call.argument<Int>("ms") ?: 80
                        vibrateStrong(ms)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // 持屏通道：面板/键盘当遥控器用时不能自动熄屏——熄屏会把 WSS 挂起，
        // 回到面板时看着「已连接」其实按键全丢（用户 2026-11-18 实测）。
        // FLAG_KEEP_SCREEN_ON 不需要 WAKE_LOCK 权限，窗口不可见即自动失效。
        // 运行日志通道：Dart 侧 AppLog 与全局异常经此写入落盘文件（10 天滚动）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "movo/log")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "append" -> {
                        val level = call.argument<String>("level") ?: "I"
                        val tag = call.argument<String>("tag") ?: "Dart"
                        val msg = call.argument<String>("msg") ?: ""
                        MoVoLog.fromDart(level, tag, msg)
                        result.success(null)
                    }
                    "read" -> result.success(MoVoLog.read(call.argument<Int>("maxLines") ?: 2000))
                    "clear" -> {
                        MoVoLog.clear()
                        result.success(null)
                    }
                    "exportPath" -> result.success(MoVoLog.exportPath())
                    else -> result.notImplemented()
                }
            }
        // 视频媒体库通道：内置视频选择面板用（查 MediaStore 只列视频文件，
        // 替代系统 DocumentsUI——那边不认自定义扩展、也没有明确的返回钮）。
        // 2142 重构：所有 handler 统一走 guardedMedia { }，异常不外泄、每步记 MoVoLog。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "movo/media")
            .setMethodCallHandler { call, result ->
                val t0 = System.currentTimeMillis()
                when (call.method) {
                    "requestVideoPerm" -> requestVideoPerm(result)
                    "listVideos" -> guardedMedia("listVideos", result) {
                        val has = hasVideoPerm()
                        MoVoLog.d("MoVoMedia", "listVideos hasVideoPerm=$has")
                        if (!has) {
                            MoVoLog.w("MoVoMedia", "listVideos 权限缺失，返回空（调用方回退系统选择器）")
                            emptyList<Map<String, Any>>()
                        } else {
                            val list = listVideos()
                            MoVoLog.i("MoVoMedia", "listVideos 返回 ${list.size} 条，耗时 ${System.currentTimeMillis() - t0}ms")
                            list
                        }
                    }
                    "listZips" -> guardedMedia("listZips", result) {
                        // 2141/2142：不用任何权限 API 当前置门（厂商 ROM 误报曾致整条
                        // 功能自断）；listZips 内部 File API 直扫 + MediaStore 兜底。
                        val list = listZips()
                        MoVoLog.i("MoVoMedia", "listZips 返回 ${list.size} 条，耗时 ${System.currentTimeMillis() - t0}ms")
                        list
                    }
                    "requestAllFiles" -> requestAllFiles(result)
                    // 把选中的 zip 原生搬运到 cache（保留原文件名）：
                    // A13+ 分区存储下 Dart 端 File 读其他应用的非媒体文件会被拒，
                    // 原生端先走 File，被拒再走 MediaStore 流。
                    "stageZip" -> guardedMedia("stageZip", result) {
                        val path = call.argument<String>("path") ?: ""
                        MoVoLog.d("MoVoMedia", "stageZip path=$path")
                        val staged = stageZip(path)
                        MoVoLog.i("MoVoMedia", "stageZip ${if (staged == null) "失败" else "成功 -> $staged"}，耗时 ${System.currentTimeMillis() - t0}ms")
                        staged
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "movo/screen")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "keepAwake" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        runOnUiThread {
                            if (on) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        btHid = BluetoothHidController.get(this).also {
            it.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        }
        keySound = KeySoundPlayer(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    /**
     * 强震动：[ms] 毫秒、最大幅度的单次震动，用于面板按键的明确触觉反馈。
     * 系统 HapticFeedback.mediumImpact() 在部分机型上几乎无感，这里直接驱动 Vibrator。
     */
    private fun vibrateStrong(ms: Int) {
        val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
        if (vibrator?.hasVibrator() != true) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator.vibrate(
                VibrationEffect.createOneShot(ms.toLong(), VibrationEffect.DEFAULT_AMPLITUDE)
            )
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(ms.toLong())
        }
    }

    private fun recognizerIntent(localeTag: String?): Intent =
        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
            )
            if (!localeTag.isNullOrBlank()) {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, localeTag)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, localeTag)
            }
        }

    private fun launchRecognizer(localeTag: String?, result: MethodChannel.Result) {
        if (pendingSpeech != null) {
            result.success(null)
            return
        }

        val intent = recognizerIntent(localeTag)
        if (intent.resolveActivity(packageManager) != null) {
            pendingSpeech = result
            try {
                startActivityForResult(intent, REQ_SPEECH)
            } catch (e: Exception) {
                pendingSpeech = null
                result.error("failed", e.message, null)
            }
            return
        }

        if (SpeechRecognizer.isRecognitionAvailable(this)) {
            pendingLocale = localeTag
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                != PackageManager.PERMISSION_GRANTED
            ) {
                pendingSpeech = result
                requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_MIC)
            } else {
                startHeadless(localeTag, result)
            }
            return
        }

        result.error("unavailable", diagnostics(), null)
    }

    private fun startHeadless(localeTag: String?, result: MethodChannel.Result) {
        if (pendingSpeech != null) {
            result.success(null)
            return
        }
        val r = try {
            SpeechRecognizer.createSpeechRecognizer(this)
        } catch (e: Exception) {
            result.error("failed", e.message, null)
            return
        }
        pendingSpeech = result
        recognizer = r
        r.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onEvent(eventType: Int, params: Bundle?) {}
            override fun onPartialResults(partialResults: Bundle?) {}

            override fun onResults(results: Bundle?) {
                val text = results
                    ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull()
                finishHeadless(text, null)
            }

            override fun onError(error: Int) {
                if (error == SpeechRecognizer.ERROR_NO_MATCH ||
                    error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT
                ) {
                    finishHeadless(null, null)
                } else {
                    finishHeadless(null, "recognizer_error=$error ${diagnostics()}")
                }
            }
        })

        val listenIntent = recognizerIntent(localeTag).apply {
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        try {
            r.startListening(listenIntent)
        } catch (e: Exception) {
            finishHeadless(null, "start_failed=${e.message}")
        }
    }

    private fun finishHeadless(text: String?, error: String?) {
        try {
            recognizer?.destroy()
        } catch (_: Exception) {
        }
        recognizer = null
        val pending = pendingSpeech ?: return
        pendingSpeech = null
        when {
            !text.isNullOrEmpty() -> pending.success(text)
            error != null -> pending.error("failed", error, null)
            else -> pending.success(null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_SPEECH) return
        val pending = pendingSpeech ?: return
        pendingSpeech = null
        val spoken = if (resultCode == Activity.RESULT_OK) {
            data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()
        } else {
            null
        }
        pending.success(spoken)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        btHid?.onRequestPermissionsResult(requestCode, grantResults)
        if (requestCode == REQ_ALLFILES) {
            val pending = pendingMedia
            pendingMedia = null
            val granted = hasAllFiles()
            MoVoLog.i("MoVoMedia", "REQ_ALLFILES 结果 granted=$granted（注意：部分 ROM 会误报）")
            pending?.success(granted)
            return
        }
        if (requestCode == REQ_MEDIA) {
            val pending = pendingMedia
            pendingMedia = null
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            MoVoLog.i("MoVoMedia", "REQ_MEDIA 结果 granted=$granted")
            pending?.success(granted)
            return
        }
        if (requestCode != REQ_MIC) return
        val pending = pendingSpeech ?: return
        pendingSpeech = null
        if (grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        ) {
            startHeadless(pendingLocale, pending)
        } else {
            pending.error("permission", "RECORD_AUDIO denied", null)
        }
    }

    override fun onDestroy() {
        // 只拆通道，不 dispose：HID 注册由进程级单例持有（常驻服务也在用），
        // Activity 退出/被划掉不能让键盘掉线。
        btHid?.detach()
        btHid = null
        try {
            recognizer?.destroy()
        } catch (_: Exception) {
        }
        recognizer = null
        super.onDestroy()
    }

    private fun diagnostics(): String {
        val services = try {
            packageManager
                .queryIntentServices(Intent("android.speech.RecognitionService"), 0)
                .mapNotNull { it.serviceInfo?.packageName }
                .distinct()
        } catch (e: Exception) {
            emptyList()
        }
        val imes = try {
            (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
                .enabledInputMethodList
                .map { it.packageName }
                .distinct()
        } catch (e: Exception) {
            emptyList()
        }
        val secure = try {
            Settings.Secure.getString(contentResolver, "voice_recognition_service")
        } catch (e: Exception) {
            null
        }
        return "services=[${services.joinToString(",")}] imes=[${imes.joinToString(",")}] secure=$secure"
    }

    /**
     * 2142 兜底阶梯的统一守卫：handler 内部任何异常都在这里收口，
     * 记一条带机型信息的日志后给调用方一个安全的空值，绝不把异常抛回 Dart
     * （抛回去会让整条 import 流程走进 catch、静默回退系统选择器，现场无法还原）。
     */
    private inline fun <reified T> guardedMedia(
        method: String,
        result: MethodChannel.Result,
        block: () -> T,
    ) {
        try {
            result.success(block())
        } catch (e: Exception) {
            MoVoLog.e("MoVoMedia", "$method 未捕获异常（brand=${Build.BRAND} sdk=${Build.VERSION.SDK_INT}）", e)
            val fallback: Any? = when (T::class) {
                List::class -> emptyList<Any>()
                String::class -> null
                Boolean::class -> false
                else -> null
            }
            result.success(fallback)
        }
    }

    private fun hasAllFiles(): Boolean =
        android.os.Environment.isExternalStorageManager()

    /** 跳系统「所有文件访问」授权页；返回后由 Dart 侧重查。 */
    private fun requestAllFiles(result: MethodChannel.Result) {
        if (hasAllFiles()) {
            result.success(true)
            return
        }
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                android.net.Uri.parse("package:$packageName"),
            )
            startActivityForResult(intent, REQ_ALLFILES)
            // 结果在 onActivityResult 里按授权状态回传。
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun hasVideoPerm(): Boolean {
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
            Manifest.permission.READ_MEDIA_VIDEO
        else
            Manifest.permission.READ_EXTERNAL_STORAGE
        return checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestVideoPerm(result: MethodChannel.Result) {
        if (hasVideoPerm()) {
            result.success(true)
            return
        }
        pendingMedia = result
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
            Manifest.permission.READ_MEDIA_VIDEO
        else
            Manifest.permission.READ_EXTERNAL_STORAGE
        requestPermissions(arrayOf(perm), REQ_MEDIA)
    }

    /**
     * 系统媒体库里的全部视频：按加入时间倒序，路径/名称/大小/时长。
     * 兜底阶梯：MediaStore 查询（主）→ File API 直扫常用目录（备）。
     * 与 zip 同源思路——部分 ROM 的 MediaStore 查询返回空但文件确实在。
     * 任一层异常都记录后继续，绝不因单点失败让整条功能自断。
     */
    private fun listVideos(): List<Map<String, Any>> {
        val primary = queryVideosMediaStore()
        if (primary.isNotEmpty()) {
            MoVoLog.i("MoVoMedia", "listVideos 主路径(MediaStore)命中 ${primary.size} 条")
            return primary
        }
        MoVoLog.w("MoVoMedia", "listVideos 主路径为空，降级 File API 直扫视频目录")
        val fallback = scanVideoFiles()
        MoVoLog.i("MoVoMedia", "listVideos 备用路径(File)返回 ${fallback.size} 条")
        return fallback
    }

    private fun queryVideosMediaStore(): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()
        val proj = arrayOf(
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.DATA,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.DURATION,
        )
        try {
            contentResolver.query(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                proj, null, null,
                "${MediaStore.Video.Media.DATE_ADDED} DESC",
            )?.use { c ->
                val iName = c.getColumnIndex(MediaStore.Video.Media.DISPLAY_NAME)
                val iData = c.getColumnIndex(MediaStore.Video.Media.DATA)
                val iSize = c.getColumnIndex(MediaStore.Video.Media.SIZE)
                val iDur = c.getColumnIndex(MediaStore.Video.Media.DURATION)
                while (c.moveToNext()) {
                    val path = if (iData >= 0) (c.getString(iData) ?: "") else ""
                    if (path.isEmpty()) continue
                    out.add(mapOf(
                        "path" to path,
                        "name" to if (iName >= 0) (c.getString(iName) ?: path.substringAfterLast('/')) else path.substringAfterLast('/'),
                        "size" to if (iSize >= 0) c.getLong(iSize) else 0L,
                        "duration" to if (iDur >= 0) c.getLong(iDur) else 0L,
                    ))
                }
            }
        } catch (e: Exception) {
            MoVoLog.w("MoVoMedia", "queryVideosMediaStore 异常: ${e.message}", e)
        }
        return out
    }

    /** 备用：File API 直扫 Download/Movies/DCIM 两层，按扩展名识别视频。 */
    private fun scanVideoFiles(): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()
        val exts = setOf("mp4", "webm", "mkv", "mov", "3gp")
        try {
            val root = android.os.Environment.getExternalStorageDirectory()
            for (d in listOf("Download", "Movies", "DCIM")) {
                scanFilesByExt(java.io.File(root, d), 0, exts, out) { f ->
                    mapOf(
                        "path" to f.absolutePath,
                        "name" to f.name,
                        "size" to f.length(),
                        "duration" to 0L,
                        "mtime" to f.lastModified(),
                    )
                }
            }
            out.sortByDescending { (it["mtime"] as? Long) ?: 0L }
        } catch (e: Exception) {
            MoVoLog.w("MoVoMedia", "scanVideoFiles 异常: ${e.message}", e)
        }
        return out
    }

    /**
     * 列出 zip：兜底阶梯 = File API 直扫（主）→ MediaStore.Files 查询（备）。
     * 2141 根因：不能用 hasAllFiles()/isExternalStorageManager() 当前置门——
     * 厂商 ROM 上该 API 会误报 false，让整条功能自断。这里彻底不问权限，
     * 直接扫、扫到即用；只有两层都空才返回空列表（Dart 侧回退系统选择器）。
     */
    private fun listZips(): List<Map<String, Any>> {
        // 主路径：File API 直扫常用目录。
        val primary = mutableListOf<Map<String, Any>>()
        try {
            val root = android.os.Environment.getExternalStorageDirectory()
            MoVoLog.d("MoVoZip", "fileScan root=${root.absolutePath} canRead=${root.canRead()} hasAllFiles=${hasAllFiles()}")
            for (d in listOf("Download", "Documents", "DCIM", "MoVo")) {
                val dir = java.io.File(root, d)
                val before = primary.size
                scanFilesByExt(dir, 0, setOf("zip"), primary) { f ->
                    mapOf(
                        "path" to f.absolutePath,
                        "name" to f.name,
                        "size" to f.length(),
                        "mtime" to f.lastModified(),
                    )
                }
                MoVoLog.d("MoVoZip", "dir=$d exists=${dir.exists()} +${primary.size - before}")
            }
            if (primary.isNotEmpty()) {
                primary.sortByDescending { (it["mtime"] as? Long) ?: 0L }
                MoVoLog.i("MoVoZip", "主路径(File)命中 ${primary.size} 个 zip")
                return primary
            }
            MoVoLog.w("MoVoZip", "主路径(File)为空，降级 MediaStore.Files 查询")
        } catch (e: Exception) {
            MoVoLog.e("MoVoZip", "fileScan 异常: ${e.message}", e)
        }

        // 备用路径：MediaStore.Files 查询（部分机型 File API 被分区存储挡住时）。
        val fallback = mutableListOf<Map<String, Any>>()
        try {
            val collection = MediaStore.Files.getContentUri("external")
            val proj = arrayOf(
                MediaStore.Files.FileColumns.DISPLAY_NAME,
                MediaStore.Files.FileColumns.DATA,
                MediaStore.Files.FileColumns.SIZE,
            )
            contentResolver.query(
                collection, proj,
                "${MediaStore.Files.FileColumns.DATA} LIKE ?",
                arrayOf("%.zip"),
                "${MediaStore.Files.FileColumns.DATE_ADDED} DESC",
            )?.use { c ->
                val iName = c.getColumnIndex(MediaStore.Files.FileColumns.DISPLAY_NAME)
                val iData = c.getColumnIndex(MediaStore.Files.FileColumns.DATA)
                val iSize = c.getColumnIndex(MediaStore.Files.FileColumns.SIZE)
                while (c.moveToNext()) {
                    val path = if (iData >= 0) (c.getString(iData) ?: "") else ""
                    if (path.isEmpty()) continue
                    fallback.add(mapOf(
                        "path" to path,
                        "name" to if (iName >= 0) (c.getString(iName) ?: path.substringAfterLast('/')) else path.substringAfterLast('/'),
                        "size" to if (iSize >= 0) c.getLong(iSize) else 0L,
                    ))
                }
            }
        } catch (e: Exception) {
            MoVoLog.w("MoVoZip", "MediaStore 兜底异常: ${e.message}", e)
        }
        MoVoLog.i("MoVoZip", "备用路径(MediaStore)返回 ${fallback.size} 个 zip")
        return fallback
    }

    /** 递归扫指定扩展名的文件（限两层深），mapper 由调用方构造条目。 */
    private fun scanFilesByExt(
        dir: java.io.File,
        depth: Int,
        exts: Set<String>,
        out: MutableList<Map<String, Any>>,
        mapper: (java.io.File) -> Map<String, Any>,
    ) {
        if (depth > 2) return
        val files = try {
            dir.listFiles() ?: return
        } catch (_: Exception) {
            return
        }
        for (f in files) {
            if (f.isDirectory) {
                scanFilesByExt(f, depth + 1, exts, out, mapper)
            } else if (f.length() > 0 && exts.any { f.name.endsWith(".$it", ignoreCase = true) }) {
                out.add(mapper(f))
            }
        }
    }

    /**
     * 原生搬运 zip 到 cache（保留原文件名）；兜底阶梯：
     * ① File 直读（分区存储可直读时最快）→ ② MediaStore 按 DATA 查 ID 取流 →
     * ③ 直接把传入 path 当 content:// Uri 开流（系统选择器返回的常是 Uri）。
     * 全失败才返回 null（Dart 提示改用系统选择器）。
     */
    private fun stageZip(path: String): String? {
        if (path.isEmpty()) return null
        val name = path.substringAfterLast('/').substringBefore('?')
        val dest = java.io.File(cacheDir, name.ifEmpty { "staged.zip" })

        // ① File 直读
        try {
            java.io.File(path).inputStream().use { input ->
                dest.outputStream().use { output -> input.copyTo(output) }
            }
            if (dest.length() > 0) {
                MoVoLog.i("MoVoMedia", "stageZip 层① File直读成功 size=${dest.length()}")
                return dest.absolutePath
            }
        } catch (e: Exception) {
            MoVoLog.d("MoVoMedia", "stageZip 层① File直读失败: ${e.message}")
        }

        // ② MediaStore 按 DATA 查 ID 取流
        try {
            val collection = MediaStore.Files.getContentUri("external")
            contentResolver.query(
                collection,
                arrayOf(MediaStore.Files.FileColumns._ID),
                "${MediaStore.Files.FileColumns.DATA} = ?",
                arrayOf(path), null,
            )?.use { c ->
                if (c.moveToFirst()) {
                    val id = c.getLong(0)
                    val uri = android.content.ContentUris.withAppendedId(collection, id)
                    contentResolver.openInputStream(uri)?.use { input ->
                        dest.outputStream().use { output -> input.copyTo(output) }
                    }
                    if (dest.length() > 0) {
                        MoVoLog.i("MoVoMedia", "stageZip 层② MediaStore流成功 size=${dest.length()}")
                        return dest.absolutePath
                    }
                }
            }
        } catch (e: Exception) {
            MoVoLog.d("MoVoMedia", "stageZip 层② MediaStore流失败: ${e.message}")
        }

        // ③ 传入 path 本身是 content:// Uri（系统选择器/外部 App 分享场景）
        try {
            if (path.startsWith("content://")) {
                val uri = android.net.Uri.parse(path)
                contentResolver.openInputStream(uri)?.use { input ->
                    dest.outputStream().use { output -> input.copyTo(output) }
                }
                if (dest.length() > 0) {
                    MoVoLog.i("MoVoMedia", "stageZip 层③ 直接Uri流成功 size=${dest.length()}")
                    return dest.absolutePath
                }
            }
        } catch (e: Exception) {
            MoVoLog.d("MoVoMedia", "stageZip 层③ 直接Uri流失败: ${e.message}")
        }

        MoVoLog.w("MoVoMedia", "stageZip 三层全失败 path=$path")
        return null
    }

    private companion object {
        const val REQ_SPEECH = 0x4D56
        const val REQ_MIC = 0x4D57
        const val REQ_MEDIA = 0x4D58
        const val REQ_ALLFILES = 0x4D59
    }
}
