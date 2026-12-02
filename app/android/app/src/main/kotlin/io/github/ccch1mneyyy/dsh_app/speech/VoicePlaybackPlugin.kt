package io.github.ccch1mneyyy.dsh_app.speech

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.util.Locale

/**
 * Her voice on Android: MethodChannel `dsh/companion_voice` (lib/speech/voice_playback.dart).
 *
 * The phone's own synthesizer reads `speak` {id, text, flush, pitch, rate}; fetched sentences play
 * from a file with `play` {id, path}. `ready` {language} answers whether the engine can speak that
 * language; `stop` silences whatever is speaking.
 *
 * Events come back as `event` calls with `type`: `start` {id}, `range` {id, start, end} (the
 * characters being spoken now), and exactly one of `done`, `stopped` or `error` per accepted id.
 * An id is accepted only when the call answers true.
 *
 * The id Dart sends is not unique over time: the same sentence is spoken again after a stop or a
 * flush. So the plugin never keys its work on that id alone — every accepted request takes the next
 * token; the synthesizer echoes it back and a [Clip] keeps it while it owns the player. A callback
 * for an older request finds its token gone and says nothing about the newer one.
 *
 * `play` answers true only after the file is open and the player holds its descriptor, because the
 * caller deletes the fetched sentence as soon as it is accepted; nothing is opened by path later.
 */
class VoicePlaybackPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var appContext: Context
    private lateinit var methods: MethodChannel
    private val main = Handler(Looper.getMainLooper())
    private val audio: AudioManager? by lazy { appContext.getSystemService(AudioManager::class.java) }

    /** Bumped by every attach and detach: anything started under an older value is stale. */
    private var generation = 0L

    /**
     * Bumped by attach, detach and stop: a speak still waiting for the engine must not begin
     * after a stop that has already silenced the voice.
     */
    private var epoch = 0L

    private var synth: Synth? = null
    private var system: TextToSpeech? = null
    private var ttsState = TtsState.IDLE
    private val ttsWaiters = ArrayList<(Boolean) -> Unit>()

    /** The instrumented tests stand in for the system engine; the app leaves this null. */
    internal var injected: Synth? = null

    /** Accepted utterances by the token the engine echoes back, in the order they were queued. */
    private val speaking = LinkedHashMap<String, String>()

    /**
     * The last request token handed out. Every accepted request — the phone's voice or a fetched
     * sentence — takes the next value; speech echoes it back in its utterance id, and a [Clip]
     * keeps it for as long as it owns the player.
     */
    private var serial = 0L

    private var clip: Clip? = null
    private var focus: AudioFocusRequest? = null

    /** What the plugin needs from a synthesizer; the system engine in the app. */
    internal interface Synth {
        fun setLanguage(locale: Locale): Int
        fun setPitch(pitch: Float)
        fun setSpeechRate(rate: Float)
        fun speak(text: String, token: String): Boolean
        fun stop()
        fun shutdown()
    }

    /** The progress kinds the engine reports; [type] is the name Dart reads. */
    internal enum class Kind(val type: String) {
        START("start"),
        RANGE("range"),
        DONE("done"),
        STOPPED("stopped"),
        ERROR("error"),
    }

    private class SystemSynth(private val tts: TextToSpeech) : Synth {
        override fun setLanguage(locale: Locale): Int = tts.setLanguage(locale)

        override fun setPitch(pitch: Float) {
            tts.setPitch(pitch)
        }

        override fun setSpeechRate(rate: Float) {
            tts.setSpeechRate(rate)
        }

        override fun speak(text: String, token: String): Boolean =
            tts.speak(text, TextToSpeech.QUEUE_ADD, null, token) == TextToSpeech.SUCCESS

        override fun stop() {
            tts.stop()
        }

        override fun shutdown() {
            tts.shutdown()
        }
    }

    private class Clip(
        val id: String,
        val token: Long,
        val generation: Long,
        val stream: FileInputStream,
        val player: MediaPlayer,
    ) {
        var terminal = false
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attach(binding.applicationContext, binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detach()
    }

    internal fun attach(context: Context, messenger: BinaryMessenger) {
        generation++
        epoch++
        appContext = context
        methods = MethodChannel(messenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    internal fun detach() {
        generation++
        epoch++
        if (::methods.isInitialized) methods.setMethodCallHandler(null)
        // Every request is stale before anything is stopped or released.
        speaking.clear()
        val c = clip
        clip = null
        if (c != null) {
            c.terminal = true
            abandonFocus()
        }
        runCatching { synth?.stop() }
        runCatching { synth?.shutdown() }
        synth = null
        system = null
        ttsState = TtsState.IDLE
        // Anyone still waiting on the engine is told no rather than left hanging.
        val waiting = ttsWaiters.toList()
        ttsWaiters.clear()
        for (waiter in waiting) runCatching { waiter(false) }
        // The channel is gone: the clip is released without a last event.
        if (c != null) {
            runCatching { c.player.release() }
            runCatching { c.stream.close() }
        }
    }

    /** The mount this instance is serving; a callback from an older one must not decide anything. */
    internal fun currentGeneration(): Long = generation

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ready" -> ready(call.argument<String>("language") ?: "zh-CN", result)
            "speak" -> {
                val id = call.argument<String>("id")
                val text = call.argument<String>("text")
                if (id == null || text == null) return answer(result, false)
                speak(
                    id,
                    text,
                    call.argument<Boolean>("flush") == true,
                    call.argument<Number>("pitch")?.toFloat() ?: 1f,
                    call.argument<Number>("rate")?.toFloat() ?: 1f,
                    result,
                )
            }
            "play" -> {
                val id = call.argument<String>("id")
                val path = call.argument<String>("path")
                if (id == null || path == null) return answer(result, false)
                play(id, path, result)
            }
            "stop" -> {
                stop()
                answer(result, null)
            }
            else -> result.notImplemented()
        }
    }

    // ── The phone's voice ─────────────────────────────────────────────────

    private fun ready(language: String, result: MethodChannel.Result) {
        withTts { usable ->
            if (!usable) return@withTts answer(result, false)
            val status = runCatching { synth?.setLanguage(Locale.forLanguageTag(language)) }.getOrNull()
            answer(
                result,
                status != null &&
                    status != TextToSpeech.LANG_MISSING_DATA &&
                    status != TextToSpeech.LANG_NOT_SUPPORTED,
            )
        }
    }

    private fun speak(
        id: String,
        text: String,
        flush: Boolean,
        pitch: Float,
        rate: Float,
        result: MethodChannel.Result,
    ) {
        if (flush) stop()
        val requestedAt = epoch
        withTts { usable ->
            // The engine may answer a stop late; a request silenced before it could start is refused.
            if (requestedAt != epoch) return@withTts answer(result, false)
            val engine = synth
            if (!usable || engine == null) return@withTts answer(result, false)
            // One voice at a time: a fetched sentence under way gives way to the phone's.
            releaseClip("stopped")
            engine.setPitch(pitch)
            engine.setSpeechRate(rate)
            val token = ++serial
            // TextToSpeech names an utterance with a string; the clip id is only for debugging.
            val utterance = "$token:$id"
            speaking[utterance] = id
            val queued = runCatching { engine.speak(text, utterance) }.getOrDefault(false)
            if (!queued) {
                speaking.remove(utterance)
                answer(result, false)
            } else {
                answer(result, true)
            }
        }
    }

    private fun stop() {
        // Anything still waiting for the engine belongs to the voice that stop is silencing.
        epoch++
        // One ending per Dart id, even if the same id was queued twice.
        val ids = speaking.values.toList().distinct()
        speaking.clear()
        // Both kinds of request are given up before the engine or the player is touched: a callback
        // that arrives from here on finds its token gone and says nothing.
        releaseClip("stopped")
        runCatching { synth?.stop() }
        for (id in ids) emit("stopped", id)
    }

    /** Starts the engine once; every caller until then waits for the same answer. */
    private fun withTts(then: (Boolean) -> Unit) {
        when (ttsState) {
            TtsState.READY -> then(true)
            TtsState.FAILED -> then(false)
            TtsState.STARTING -> ttsWaiters += then
            TtsState.IDLE -> {
                ttsState = TtsState.STARTING
                ttsWaiters += then
                val gen = generation
                val fake = injected
                if (fake != null) {
                    // A stand-in is usable the moment it is installed; it reports its own progress.
                    synth = fake
                    settled(gen, true)
                    return
                }
                // Held at once so a detach before the engine reports back still shuts it down.
                val engine = runCatching {
                    TextToSpeech(appContext) { status -> main.post { settled(gen, status == TextToSpeech.SUCCESS) } }
                }.getOrNull()
                if (engine == null) {
                    settled(gen, false)
                } else {
                    system = engine
                    synth = SystemSynth(engine)
                }
            }
        }
    }

    /**
     * The engine's one-time answer. A mount that has since been detached and re-attached owns a
     * newer generation, and its engine is a different one: this answer decides nothing.
     */
    internal fun settled(gen: Long, ok: Boolean) {
        if (gen != generation || ttsState != TtsState.STARTING) return
        val engine = synth
        val usable = ok && engine != null
        ttsState = if (usable) TtsState.READY else TtsState.FAILED
        if (usable) {
            system?.setOnUtteranceProgressListener(listener)
        } else {
            runCatching { engine?.shutdown() }
            synth = null
            system = null
        }
        val waiters = ttsWaiters.toList()
        ttsWaiters.clear()
        for (waiter in waiters) runCatching { waiter(usable) }
    }

    private val listener = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String?) = onUtterance(utteranceId, Kind.START)

        override fun onRangeStart(utteranceId: String?, start: Int, end: Int, frame: Int) =
            onUtterance(utteranceId, Kind.RANGE, start, end)

        override fun onDone(utteranceId: String?) = onUtterance(utteranceId, Kind.DONE)

        override fun onStop(utteranceId: String?, interrupted: Boolean) =
            onUtterance(utteranceId, Kind.STOPPED)

        override fun onError(utteranceId: String?) = onUtterance(utteranceId, Kind.ERROR)

        override fun onError(utteranceId: String?, errorCode: Int) = onUtterance(utteranceId, Kind.ERROR)
    }

    /** Where the engine's callbacks land; the token is resolved on the main thread. */
    internal fun onUtterance(token: String?, kind: Kind, start: Int = -1, end: Int = -1) {
        if (token == null) return
        main.post { applyUtterance(token, kind, start, end) }
    }

    private fun applyUtterance(token: String, kind: Kind, start: Int, end: Int) {
        val id = speaking[token] ?: return
        when (kind) {
            Kind.START -> emit("start", id)
            Kind.RANGE -> emit("range", id, start, end)
            Kind.DONE, Kind.STOPPED, Kind.ERROR -> {
                speaking.remove(token)
                // A second queued copy of the same Dart id must not end it twice.
                if (speaking.values.none { it == id }) emit(kind.type, id)
            }
        }
    }

    // ── Fetched audio ─────────────────────────────────────────────────────

    private fun play(id: String, path: String, result: MethodChannel.Result) {
        stop()
        val stream = runCatching { FileInputStream(path) }.getOrNull() ?: return answer(result, false)
        val player = MediaPlayer()
        val c = Clip(id, ++serial, generation, stream, player)
        val opened = runCatching {
            player.setAudioAttributes(ATTRIBUTES)
            // The closure keeps the player as well as the token: a callback that reaches the main
            // thread after this request was given up must match both, not just the token.
            player.setOnPreparedListener { onPrepared(c.token, c.player) }
            player.setOnCompletionListener { onClipEvent(c.token, c.player, "done") }
            player.setOnErrorListener { _, _, _ ->
                onClipEvent(c.token, c.player, "error")
                true
            }
            // Synchronous: the descriptor is the player's from here on, so the caller may unlink
            // the file as soon as this answers.
            player.setDataSource(stream.fd)
        }
        if (opened.isFailure) {
            releaseQuietly(c)
            return answer(result, false)
        }
        clip = c
        if (runCatching { player.prepareAsync() }.isFailure) {
            clip = null
            releaseQuietly(c)
            return answer(result, false)
        }
        answer(result, true)
    }

    /** The player of the sentence now playing, so a test can name an older one. */
    internal fun currentClipPlayer(): MediaPlayer? = clip?.player

    private fun onPrepared(token: Long, player: MediaPlayer) = main.post {
        val c = clip ?: return@post
        // The current request is the one holding this token and this very player.
        if (c.token != token || c.player !== player || c.terminal) return@post
        if (!requestFocus(c)) return@post finishClip(c, "stopped")
        if (runCatching { c.player.start() }.isFailure) return@post finishClip(c, "error")
        emit("start", c.id)
    }

    /**
     * A completion, an error or a prepared player named by the request's token and its player.
     * Either one that is no longer current — stopped, replaced or detached — belongs to a
     * sentence that is over and says nothing.
     */
    private fun onClipEvent(token: Long, player: MediaPlayer, type: String) = main.post {
        val c = clip ?: return@post
        if (c.token != token || c.player !== player || c.terminal) return@post
        finishClip(c, type)
    }

    /**
     * A completion or an error from [player]. Only the clip that still holds that very player may
     * end; a player already given up speaks for a sentence that is over.
     */
    internal fun onClipEvent(player: MediaPlayer, type: String) = main.post {
        val c = clip ?: return@post
        if (c.player !== player || c.terminal) return@post
        finishClip(c, type)
    }

    private fun releaseClip(type: String) {
        val c = clip ?: return
        finishClip(c, type)
    }

    private fun finishClip(c: Clip, type: String) {
        if (clip !== c || c.terminal || c.generation != generation) return
        clip = null
        c.terminal = true
        abandonFocus()
        runCatching { c.player.release() }
        runCatching { c.stream.close() }
        emit(type, c.id)
    }

    private fun releaseQuietly(c: Clip) {
        c.terminal = true
        runCatching { c.player.release() }
        runCatching { c.stream.close() }
    }

    private fun requestFocus(owner: Clip): Boolean {
        val am = audio ?: return true
        // The listener belongs to the clip that asked; a late loss from an older request must not
        // silence the clip that has since taken over.
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(ATTRIBUTES)
            .setOnAudioFocusChangeListener { change ->
                if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
                    finishClip(owner, "stopped")
                }
            }
            .build()
        if (am.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        focus = request
        return true
    }

    private fun abandonFocus() {
        val request = focus ?: return
        focus = null
        runCatching { audio?.abandonAudioFocusRequest(request) }
    }

    // ── The channel's events ──────────────────────────────────────────────

    private fun emit(type: String, id: String, start: Int? = null, end: Int? = null) {
        val args = HashMap<String, Any?>()
        args["type"] = type
        args["id"] = id
        if (start != null) args["start"] = start
        if (end != null) args["end"] = end
        // The event belongs to the mount that asked for it. A detach or a new attach in between
        // advances the generation, and the messenger of the old mount must hear nothing more.
        val gen = generation
        main.post {
            if (gen != generation) return@post
            runCatching { methods.invokeMethod("event", args) }
        }
    }

    private fun answer(result: MethodChannel.Result, value: Any?) {
        runCatching { result.success(value) }
    }

    private enum class TtsState { IDLE, STARTING, READY, FAILED }

    companion object {
        internal const val CHANNEL = "dsh/companion_voice"

        private val ATTRIBUTES: AudioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
    }
}
