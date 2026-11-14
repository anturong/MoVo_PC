package com.movo.input

import android.content.Context
import android.media.AudioAttributes
import android.media.SoundPool
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.exp
import kotlin.math.sin
import kotlin.random.Random

/**
 * 按键音：不依赖任何音频资源，进程内用数学合成极短的点击采样，
 * 写成 16bit PCM 的 WAV 落到 cacheDir，再交给 SoundPool 播放。
 *
 * 两种音色：
 *  - buckling：屈曲弹簧的「咔」，2.4k / 3.7k 高频 + 起始噪声脉冲，衰减快；
 *  - balanced：茶轴的「嗒」，210 / 430Hz 低频为主，衰减稍慢。
 *
 * 采样是本地数值合成的，与 Bluke（AGPL-3.0）在 assets/audio 下的音源无关，
 * 不引入其音频资源，避免许可证传染。
 */
class KeySoundPlayer(context: Context, messenger: BinaryMessenger) {

    private val channel = MethodChannel(messenger, "movo/key_sound")
    private val appContext = context.applicationContext

    private val pool: SoundPool = SoundPool.Builder()
        .setMaxStreams(8)
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
        )
        .build()

    private val ids = HashMap<String, Int>()

    @Volatile
    private var ready = false

    @Volatile
    private var volume = 0.6f

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> {
                    play(
                        call.argument<String>("pack") ?: "buckling",
                        call.argument<Boolean>("down") ?: true,
                    )
                    result.success(null)
                }

                "setVolume" -> {
                    val v = (call.argument<Double>("volume") ?: 0.6).toFloat()
                    volume = v.coerceIn(0f, 1f)
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
        Thread({
            try {
                for (name in NAMES) {
                    ids[name] = load(name)
                }
                ready = true
            } catch (t: Throwable) {
                ready = false
            }
        }, "MoVoKeySound").start()
    }

    private fun play(pack: String, down: Boolean) {
        if (!ready) return
        val key = pack + (if (down) "_down" else "_up")
        val id = ids[key] ?: ids["buckling_down"] ?: return
        if (id == 0) return
        pool.play(id, volume, volume, 1, 0, 1f)
    }

    private fun load(name: String): Int {
        val file = File(appContext.cacheDir, "movo_key_$name.wav")
        if (!file.exists() || file.length() <= 44L) {
            file.writeBytes(synth(name))
        }
        return pool.load(file.absolutePath, 1)
    }

    /** 合成一段点击：正弦分量叠加指数包络，起手加一点噪声当作「键帽触底」。 */
    private fun synth(name: String): ByteArray {
        val buckling = name.startsWith("buckling")
        val down = name.endsWith("down")
        val sr = 44100
        val ms = when {
            buckling && down -> 26
            buckling -> 16
            down -> 34
            else -> 20
        }
        val n = sr * ms / 1000
        val rnd = Random(name.hashCode())
        val decay = if (buckling) 240.0 else 150.0
        val amp = if (down) 1.0 else 0.55
        val samples = ShortArray(n)

        for (i in 0 until n) {
            val t = i.toDouble() / sr
            val env = exp(-t * decay)
            var v = 0.0
            if (buckling) {
                v += sin(2.0 * Math.PI * 2480.0 * t) * 0.34
                v += sin(2.0 * Math.PI * 3720.0 * t) * 0.20
                v += sin(2.0 * Math.PI * 1180.0 * t) * 0.18
            } else {
                v += sin(2.0 * Math.PI * 210.0 * t) * 0.55
                v += sin(2.0 * Math.PI * 430.0 * t) * 0.22
            }
            v += (rnd.nextDouble() * 2.0 - 1.0) * (if (buckling) 0.30 else 0.14)
            if (i < 48) {
                v += (rnd.nextDouble() * 2.0 - 1.0) * 0.55 * (1.0 - i / 48.0)
            }
            val s = (v * env * amp * 0.85).coerceIn(-1.0, 1.0)
            samples[i] = (s * 32767.0).toInt().toShort()
        }
        return wav(samples, sr)
    }

    private fun wav(samples: ShortArray, sampleRate: Int): ByteArray {
        val dataSize = samples.size * 2
        val bb = ByteBuffer.allocate(44 + dataSize).order(ByteOrder.LITTLE_ENDIAN)
        bb.put("RIFF".toByteArray(Charsets.US_ASCII))
        bb.putInt(36 + dataSize)
        bb.put("WAVE".toByteArray(Charsets.US_ASCII))
        bb.put("fmt ".toByteArray(Charsets.US_ASCII))
        bb.putInt(16)
        bb.putShort(1.toShort())
        bb.putShort(1.toShort())
        bb.putInt(sampleRate)
        bb.putInt(sampleRate * 2)
        bb.putShort(2.toShort())
        bb.putShort(16.toShort())
        bb.put("data".toByteArray(Charsets.US_ASCII))
        bb.putInt(dataSize)
        for (s in samples) {
            bb.putShort(s)
        }
        return bb.array()
    }

    fun release() {
        try {
            pool.release()
        } catch (_: Throwable) {
        }
    }

    private companion object {
        val NAMES = listOf("buckling_down", "buckling_up", "balanced_down", "balanced_up")
    }
}
