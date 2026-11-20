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
        // 视频媒体库通道：内置视频选择面板用（查 MediaStore 只列视频文件，
        // 替代系统 DocumentsUI——那边不认自定义扩展、也没有明确的返回钮）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "movo/media")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestVideoPerm" -> requestVideoPerm(result)
                    "listVideos" -> {
                        if (!hasVideoPerm()) {
                            result.success(emptyList<Map<String, Any>>())
                        } else {
                            result.success(listVideos())
                        }
                    }
                    "listZips" -> {
                        // 2141：不再用 hasAllFiles() 当前置门（厂商 ROM 误报会
                        // 直接返回空）；listZips 内部 File API 直扫 + MediaStore 兜底。
                        result.success(listZips())
                    }
                    "requestAllFiles" -> requestAllFiles(result)
                    // 把选中的 zip 原生搬运到 cache（保留原文件名）：
                    // A13+ 分区存储下 Dart 端 File 读其他应用的非媒体文件会被拒，
                    // 原生端先走 File，被拒再走 MediaStore 流。
                    "stageZip" -> result.success(stageZip(call.argument<String>("path") ?: ""))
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
            pending?.success(hasAllFiles())
            return
        }
        if (requestCode == REQ_MEDIA) {
            val pending = pendingMedia
            pendingMedia = null
            pending?.success(
                grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
            )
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

    /** 系统媒体库里的全部视频：按加入时间倒序，路径/名称/大小/时长。 */
    private fun listVideos(): List<Map<String, Any>> {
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
                val iName = c.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
                val iData = c.getColumnIndexOrThrow(MediaStore.Video.Media.DATA)
                val iSize = c.getColumnIndexOrThrow(MediaStore.Video.Media.SIZE)
                val iDur = c.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
                while (c.moveToNext()) {
                    val path = c.getString(iData) ?: continue
                    if (path.isEmpty()) continue
                    out.add(mapOf(
                        "path" to path,
                        "name" to (c.getString(iName) ?: path.substringAfterLast('/')),
                        "size" to c.getLong(iSize),
                        "duration" to c.getLong(iDur),
                    ))
                }
            }
        } catch (_: Exception) {
            // 查询失败返回已收集的部分，空列表由 Dart 侧回退系统选择器。
        }
        return out
    }

    private fun listZips(): List<Map<String, Any>> {
        // 2141 诊断：把每一步打到 logcat，定位 A16 平板上返回空的根因。
        android.util.Log.d("MoVoZip", "listZips enter hasAllFiles=${hasAllFiles()}")
        // 2140：Android 16 上 MediaStore.Files 按 DATA 过滤返回空（真机 vivo 平板
        // 实测，shell 能查到行、应用查不到），所以直接用 File API 扫常用目录；
        // 不依赖 hasAllFiles() 前置判断——部分厂商 ROM 上该 API 误报，直接扫、扫到即用。
        run {
            val out = mutableListOf<Map<String, Any>>()
            try {
                val root = android.os.Environment.getExternalStorageDirectory()
                android.util.Log.d("MoVoZip", "root=${root.absolutePath} canRead=${root.canRead()}")
                val dirs = listOf("Download", "Documents", "DCIM", "MoVo")
                for (d in dirs) {
                    val dir = java.io.File(root, d)
                    val before = out.size
                    scanZips(dir, 0, out)
                    android.util.Log.d("MoVoZip", "dir=$d exists=${dir.exists()}+${out.size - before}")
                }
                android.util.Log.d("MoVoZip", "fileScan total=${out.size}")
                if (out.isNotEmpty()) {
                    out.sortByDescending { (it["mtime"] as? Long) ?: 0L }
                    return out
                }
            } catch (e: Exception) {
                android.util.Log.e("MoVoZip", "fileScan err=${e.message}", e)
            }
        }
        val out = mutableListOf<Map<String, Any>>()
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
                val iName = c.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DISPLAY_NAME)
                val iData = c.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DATA)
                val iSize = c.getColumnIndexOrThrow(MediaStore.Files.FileColumns.SIZE)
                while (c.moveToNext()) {
                    val path = c.getString(iData) ?: continue
                    if (path.isEmpty()) continue
                    out.add(mapOf(
                        "path" to path,
                        "name" to (c.getString(iName) ?: path.substringAfterLast('/')),
                        "size" to c.getLong(iSize),
                    ))
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    /** 递归扫 zip（限两层深），条目含 mtime 供排序。 */
    private fun scanZips(dir: java.io.File, depth: Int, out: MutableList<Map<String, Any>>) {
        if (depth > 2) return
        val files = try {
            dir.listFiles() ?: return
        } catch (_: Exception) {
            return
        }
        for (f in files) {
            if (f.isDirectory) {
                scanZips(f, depth + 1, out)
            } else if (f.name.endsWith(".zip", ignoreCase = true) && f.length() > 0) {
                out.add(mapOf(
                    "path" to f.absolutePath,
                    "name" to f.name,
                    "size" to f.length(),
                    "mtime" to f.lastModified(),
                ))
            }
        }
    }

    /** 原生搬运 zip 到 cache（保留原文件名）；返回暂存路径，失败返回 null。 */
    private fun stageZip(path: String): String? {
        if (path.isEmpty()) return null
        val dest = java.io.File(cacheDir, path.substringAfterLast('/'))
        try {
            java.io.File(path).inputStream().use { input ->
                dest.outputStream().use { output -> input.copyTo(output) }
            }
            return dest.absolutePath
        } catch (_: Exception) {
        }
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
                    return dest.absolutePath
                }
            }
        } catch (_: Exception) {
        }
        return null
    }

    private companion object {
        const val REQ_SPEECH = 0x4D56
        const val REQ_MIC = 0x4D57
        const val REQ_MEDIA = 0x4D58
        const val REQ_ALLFILES = 0x4D59
    }
}
