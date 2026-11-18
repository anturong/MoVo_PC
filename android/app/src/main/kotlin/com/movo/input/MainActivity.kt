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

    private companion object {
        const val REQ_SPEECH = 0x4D56
        const val REQ_MIC = 0x4D57
    }
}
