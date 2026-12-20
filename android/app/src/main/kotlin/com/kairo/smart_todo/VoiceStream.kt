package com.kairo.smart_todo

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.math.sqrt

/**
 * Full-duplex audio for the live voice conversation:
 *  - mic: 16 kHz mono PCM16 in 100 ms chunks (VOICE_COMMUNICATION source, so the
 *    platform echo canceller / noise suppressor run), streamed to Dart;
 *  - speaker: 24 kHz mono PCM16 from Gemini, queued and played gap-free,
 *    flushable instantly when the user interrupts.
 * Uses only android.media; no SDKs.
 */
class VoiceStream(
    private val context: Context,
    private val onMic: (ByteArray, Double) -> Unit,
    private val onSpeaking: (Boolean) -> Unit,
    private val onError: (String) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private var record: AudioRecord? = null
    private var track: AudioTrack? = null
    private var micThread: Thread? = null
    private var playThread: Thread? = null
    private val queue = LinkedBlockingQueue<ByteArray>()
    @Volatile private var running = false
    @Volatile private var muted = false
    @Volatile private var generation = 0
    @Volatile private var framesWritten = 0L
    private var speaking = false
    private var aec: AcousticEchoCanceler? = null
    private var ns: NoiseSuppressor? = null
    private var agc: AutomaticGainControl? = null
    private var focus: AudioFocusRequest? = null

    var echoCancel = false
        private set

    companion object {
        const val IN_RATE = 16000
        const val OUT_RATE = 24000
        const val CHUNK = IN_RATE / 10 * 2 // 100 ms of 16-bit mono
    }

    @SuppressLint("MissingPermission") // checked by Dart before start()
    fun start(): Boolean {
        if (running) return true
        val minIn = AudioRecord.getMinBufferSize(IN_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val rec = try {
            AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, IN_RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(minIn, CHUNK * 4))
        } catch (e: Exception) {
            onError("Microphone unavailable: ${e.message}"); return false
        }
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release(); onError("Microphone is busy or unavailable."); return false
        }
        val sid = rec.audioSessionId
        if (AcousticEchoCanceler.isAvailable()) aec = AcousticEchoCanceler.create(sid)?.apply { enabled = true }
        if (NoiseSuppressor.isAvailable()) ns = NoiseSuppressor.create(sid)?.apply { enabled = true }
        if (AutomaticGainControl.isAvailable()) agc = AutomaticGainControl.create(sid)?.apply { enabled = true }
        echoCancel = aec?.enabled == true

        val minOut = AudioTrack.getMinBufferSize(OUT_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val trk = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANT)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(OUT_RATE)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
            .setBufferSizeInBytes(maxOf(minOut, OUT_RATE / 5 * 2)) // ~200 ms
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()

        requestFocus()
        record = rec
        track = trk
        running = true
        muted = false
        queue.clear()
        framesWritten = 0
        rec.startRecording()
        trk.play()

        micThread = Thread({ micLoop(rec) }, "kairo-mic").apply { start() }
        playThread = Thread({ playLoop(trk) }, "kairo-speaker").apply { start() }
        return true
    }

    private fun micLoop(rec: AudioRecord) {
        val buf = ByteArray(CHUNK)
        while (running) {
            var off = 0
            while (off < CHUNK && running) {
                val n = rec.read(buf, off, CHUNK - off)
                if (n <= 0) { if (n < 0) { main.post { onError("Microphone read failed ($n)") }; return }; continue }
                off += n
            }
            if (!running) break
            val chunk = if (muted) ByteArray(CHUNK) else buf.copyOf()
            val level = rms(chunk)
            main.post { if (running) onMic(chunk, level) }
        }
    }

    private fun playLoop(trk: AudioTrack) {
        while (running) {
            val data = queue.poll(60, TimeUnit.MILLISECONDS)
            if (data != null) {
                val gen = generation
                setSpeaking(true)
                var off = 0
                while (off < data.size && running && gen == generation) {
                    val n = trk.write(data, off, data.size - off)
                    if (n <= 0) break
                    off += n
                }
                framesWritten += off / 2
            } else if (speaking) {
                // Queue drained: speaking ends once the hardware has played what we wrote.
                val head = trk.playbackHeadPosition.toLong() and 0xffffffffL
                if (head >= framesWritten - OUT_RATE / 50) setSpeaking(false)
            }
        }
    }

    private fun setSpeaking(on: Boolean) {
        if (speaking == on) return
        speaking = on
        main.post { onSpeaking(on) }
    }

    fun play(pcm: ByteArray) {
        if (running && pcm.isNotEmpty()) queue.offer(pcm)
    }

    /** Drops everything queued or buffered (the user interrupted). */
    fun flush() {
        generation++
        queue.clear()
        track?.let {
            try {
                it.pause(); it.flush(); it.play()
            } catch (_: Exception) {}
            framesWritten = (it.playbackHeadPosition.toLong() and 0xffffffffL)
        }
        setSpeaking(false)
    }

    fun setMuted(m: Boolean) { muted = m }

    fun stop() {
        if (!running) return
        running = false
        generation++
        queue.clear()
        micThread?.join(400); playThread?.join(400)
        micThread = null; playThread = null
        try { record?.stop() } catch (_: Exception) {}
        record?.release(); record = null
        try { track?.pause(); track?.flush(); track?.stop() } catch (_: Exception) {}
        track?.release(); track = null
        aec?.release(); ns?.release(); agc?.release()
        aec = null; ns = null; agc = null
        abandonFocus()
        if (speaking) { speaking = false; onSpeaking(false) }
    }

    private fun requestFocus() {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANT)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .build()
        am.requestAudioFocus(req)
        focus = req
    }

    private fun abandonFocus() {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        focus?.let { am.abandonAudioFocusRequest(it) }
        focus = null
    }

    private fun rms(b: ByteArray): Double {
        var sum = 0.0
        var i = 0
        while (i + 1 < b.size) {
            val s = ((b[i + 1].toInt() shl 8) or (b[i].toInt() and 0xff)).toShort().toDouble()
            sum += s * s
            i += 2
        }
        return sqrt(sum / (b.size / 2).coerceAtLeast(1)) / 32768.0
    }
}
