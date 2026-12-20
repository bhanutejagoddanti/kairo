package com.kairo.smart_todo

import android.Manifest
import android.app.AlarmManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/**
 * Hosts the Flutter UI and implements the `kairo/native` channel using Android
 * system services only: SpeechRecognizer, TextToSpeech, AlarmManager +
 * NotificationManager, and the AndroidKeyStore. No third-party SDKs.
 */
class MainActivity : FlutterActivity() {
    private lateinit var channel: MethodChannel
    private var recognizer: SpeechRecognizer? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingSpeech: Pair<String, String>? = null
    private var pendingPermResult: MethodChannel.Result? = null
    private var launchTaskId: String? = null
    private var voice: VoiceStream? = null

    companion object {
        private const val REQ_MIC = 41
        private const val REQ_NOTIFY = 42
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        launchTaskId = intent?.getStringExtra(AlarmReceiver.EXTRA_TASK_ID)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intent.getStringExtra(AlarmReceiver.EXTRA_TASK_ID)?.let {
            channel.invokeMethod("notification.tap", mapOf("taskId" to it))
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kairo/native")
        channel.setMethodCallHandler { call, result -> handle(call, result) }
        voice = VoiceStream(
            this,
            onMic = { pcm, level -> channel.invokeMethod("voice.mic", mapOf("pcm" to pcm, "level" to level)) },
            onSpeaking = { on -> channel.invokeMethod("voice.speaking", mapOf("on" to on)) },
            onError = { msg -> channel.invokeMethod("voice.error", mapOf("message" to msg)) },
        )
    }

    override fun onDestroy() {
        voice?.stop()
        recognizer?.destroy()
        tts?.shutdown()
        super.onDestroy()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                // ---------------- permissions
                "perm.mic" -> requestPerm(Manifest.permission.RECORD_AUDIO, REQ_MIC, result)
                "perm.notify" -> {
                    if (Build.VERSION.SDK_INT >= 33) {
                        requestPerm(Manifest.permission.POST_NOTIFICATIONS, REQ_NOTIFY, result)
                    } else result.success(true)
                }

                // ---------------- speech recognition
                "speech.available" -> result.success(SpeechRecognizer.isRecognitionAvailable(this))
                "speech.start" -> { startListening(call.argument<String>("locale") ?: ""); result.success(null) }
                "speech.stop" -> { recognizer?.stopListening(); result.success(null) }
                "speech.cancel" -> { recognizer?.cancel(); result.success(null) }

                // ---------------- live voice (full-duplex PCM streaming)
                "voice.start" -> {
                    val v = voice!!
                    val ok = v.start()
                    result.success(mapOf("ok" to ok, "echoCancel" to v.echoCancel))
                }
                "voice.play" -> { voice?.play(call.argument<ByteArray>("pcm") ?: ByteArray(0)); result.success(null) }
                "voice.flush" -> { voice?.flush(); result.success(null) }
                "voice.mute" -> { voice?.setMuted(call.argument<Boolean>("muted") == true); result.success(null) }
                "voice.stop" -> { voice?.stop(); result.success(null) }

                // ---------------- text to speech
                "tts.speak" -> { speak(call.argument<String>("text") ?: "", call.argument<String>("locale") ?: ""); result.success(null) }
                "tts.stop" -> { tts?.stop(); result.success(null) }

                // ---------------- notifications
                "notify.enabled" -> result.success(Notifier.enabled(this))
                "notify.canExact" -> result.success(Notifier.canExact(this))
                "notify.exactSettings" -> {
                    if (Build.VERSION.SDK_INT >= 31) {
                        startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:$packageName")))
                    }
                    result.success(null)
                }
                "notify.schedule" -> {
                    Notifier.schedule(
                        this,
                        call.argument<Int>("id")!!,
                        (call.argument<Number>("at")!!).toLong(),
                        call.argument<String>("title") ?: "",
                        call.argument<String>("body") ?: "",
                        call.argument<String>("taskId"),
                    )
                    result.success(null)
                }
                "notify.cancel" -> { Notifier.cancel(this, call.argument<Int>("id")!!); result.success(null) }
                "notify.launchTask" -> { result.success(launchTaskId); launchTaskId = null }

                // ---------------- secure storage
                "secure.write" -> { SecureStore.write(this, call.argument<String>("key")!!, call.argument<String>("value")!!); result.success(null) }
                "secure.read" -> result.success(SecureStore.read(this, call.argument<String>("key")!!))
                "secure.delete" -> { SecureStore.delete(this, call.argument<String>("key")!!); result.success(null) }

                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("native_error", e.message, null)
        }
    }

    // ------------------------------------------------------------ permissions

    private fun requestPerm(perm: String, code: Int, result: MethodChannel.Result) {
        if (checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED) {
            result.success(true); return
        }
        pendingPermResult?.success(false)
        pendingPermResult = result
        requestPermissions(arrayOf(perm), code)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_MIC || requestCode == REQ_NOTIFY) {
            pendingPermResult?.success(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
            pendingPermResult = null
        }
    }

    // ------------------------------------------------------- speech recognition

    /**
     * attempt 0: on-device recognition in the requested language.
     * attempt 1: same language, online recognizer allowed (offline pack missing).
     * attempt 2: recognizer's own default language.
     * Errors 12/13 (language not supported / unavailable) step to the next attempt.
     */
    private fun startListening(locale: String, attempt: Int = 0) {
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            channel.invokeMethod("speech.error", mapOf("code" to -2, "message" to "Speech recognition is not available on this device"))
            return
        }
        recognizer?.destroy()
        recognizer = SpeechRecognizer.createSpeechRecognizer(this).apply {
            setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {
                    channel.invokeMethod("speech.level", mapOf("rms" to rmsdB.toDouble()))
                }
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() { channel.invokeMethod("speech.end", null) }
                override fun onError(error: Int) {
                    val langProblem = error == 12 || error == 13 // ERROR_LANGUAGE_NOT_SUPPORTED / _UNAVAILABLE
                    if (langProblem && attempt < 2) {
                        runOnUiThread { startListening(locale, attempt + 1) }
                        return
                    }
                    channel.invokeMethod("speech.error", mapOf("code" to error, "message" to speechError(error)))
                }
                override fun onResults(results: Bundle?) {
                    val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull() ?: ""
                    channel.invokeMethod("speech.final", mapOf("text" to text))
                }
                override fun onPartialResults(partial: Bundle?) {
                    val text = partial?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull() ?: ""
                    channel.invokeMethod("speech.partial", mapOf("text" to text))
                }
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
        }
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            if (attempt < 2) {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, if (locale.isNotEmpty()) locale else Locale.getDefault().toLanguageTag())
            }
            // Prefer on-device recognition first (works offline); fall back to online.
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, attempt == 0)
        }
        recognizer?.startListening(intent)
    }

    private fun speechError(code: Int): String = when (code) {
        SpeechRecognizer.ERROR_NO_MATCH -> "I didn't catch that. Try again."
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "No speech detected."
        SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "Speech service needs a network connection."
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "Microphone permission is required."
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "Speech recognizer is busy."
        SpeechRecognizer.ERROR_AUDIO -> "Microphone error."
        12, 13 -> "No speech recognition is available for this language. Install a voice pack in Android Settings → Speech, or change the language in Kairo Settings."
        SpeechRecognizer.ERROR_SERVER, SpeechRecognizer.ERROR_CLIENT -> "Speech service error. Try again."
        else -> "Speech recognition error ($code)."
    }

    // ------------------------------------------------------------- TTS

    private fun speak(text: String, locale: String) {
        if (text.isBlank()) return
        if (tts == null) {
            pendingSpeech = text to locale
            tts = TextToSpeech(this) { status ->
                ttsReady = status == TextToSpeech.SUCCESS
                if (ttsReady) {
                    tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}
                        override fun onDone(utteranceId: String?) { runOnUiThread { channel.invokeMethod("tts.done", null) } }
                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) { runOnUiThread { channel.invokeMethod("tts.done", null) } }
                    })
                    pendingSpeech?.let { (t, l) -> speakNow(t, l) }
                    pendingSpeech = null
                }
            }
            return
        }
        if (ttsReady) speakNow(text, locale) else pendingSpeech = text to locale
    }

    private fun speakNow(text: String, locale: String) {
        val loc = if (locale.isNotEmpty()) Locale.forLanguageTag(locale) else Locale.getDefault()
        tts?.language = loc
        tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "kairo-${System.nanoTime()}")
    }
}
