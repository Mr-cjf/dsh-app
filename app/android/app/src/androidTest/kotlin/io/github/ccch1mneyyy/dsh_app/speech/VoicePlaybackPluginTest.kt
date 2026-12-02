package io.github.ccch1mneyyy.dsh_app.speech

import android.os.Handler
import android.os.Looper
import android.test.AndroidTestCase
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.Collections
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.sin

/**
 * The `dsh/companion_voice` contract on a device: a real channel exchange, a real file and the
 * system player. No Flutter engine is started; the messenger stands in for Dart.
 *
 * Two claims carry weight here. `play` answers true only once the player owns the file's
 * descriptor, so the caller may unlink the sentence at once and it still plays to its end. And the
 * sentence id Dart sends is reused over time, so a callback that belonged to an earlier request
 * must never end the request that has since taken that id.
 */
@Suppress("DEPRECATION")
class VoicePlaybackPluginTest : AndroidTestCase() {
    private lateinit var plugin: VoicePlaybackPlugin
    private lateinit var messenger: FakeMessenger
    private lateinit var channel: MethodChannel
    private var attached: Boolean = false

    override fun setUp() {
        super.setUp()
        plugin = VoicePlaybackPlugin()
        messenger = FakeMessenger()
        // Mounting happens on the platform thread in the app; the plugin's state assumes it.
        onMain { plugin.attach(context, messenger) }
        channel = MethodChannel(messenger, VoicePlaybackPlugin.CHANNEL)
        attached = true
    }

    override fun tearDown() {
        if (attached) {
            onMain { plugin.detach() }
            attached = false
        }
        super.tearDown()
    }

    /** 16-bit mono PCM: a 440 Hz tone long enough that a stop lands mid-play. */
    private fun wav(ms: Int = 700, rate: Int = 16000): ByteArray {
        val samples = rate * ms / 1000
        val data = ByteArray(44 + samples * 2)
        fun text(at: Int, s: String) = s.forEachIndexed { i, c -> data[at + i] = c.code.toByte() }
        fun le32(at: Int, v: Int) {
            for (i in 0 until 4) data[at + i] = ((v ushr (8 * i)) and 0xFF).toByte()
        }
        fun le16(at: Int, v: Int) {
            for (i in 0 until 2) data[at + i] = ((v ushr (8 * i)) and 0xFF).toByte()
        }
        text(0, "RIFF"); le32(4, 36 + samples * 2); text(8, "WAVE"); text(12, "fmt ")
        le32(16, 16); le16(20, 1); le16(22, 1); le32(24, rate); le32(28, rate * 2)
        le16(32, 2); le16(34, 16); text(36, "data"); le32(40, samples * 2)
        for (i in 0 until samples) {
            val v = (sin(2 * Math.PI * 440 * i / rate) * 12000).toInt()
            le16(44 + i * 2, v and 0xFFFF)
        }
        return data
    }

    private fun writeWav(ms: Int = 700): File =
        File(context.cacheDir, "voice-test-${System.nanoTime()}.wav").apply {
            FileOutputStream(this).use { it.write(wav(ms)) }
        }

    private fun call(method: String, args: Map<String, Any?>?): Any? {
        val latch = CountDownLatch(1)
        val answer = AtomicReference<Any?>()
        val failure = AtomicReference<Throwable?>()
        val onMain = Handler(Looper.getMainLooper())
        // The reply may be posted; keep the test thread off the main looper.
        Thread {
            try {
                onMain.post {
                    channel.invokeMethod(method, args, object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            answer.set(result)
                            latch.countDown()
                        }

                        override fun error(code: String, message: String?, details: Any?) {
                            failure.set(IllegalStateException("$code: $message"))
                            latch.countDown()
                        }

                        override fun notImplemented() {
                            failure.set(UnsupportedOperationException(method))
                            latch.countDown()
                        }
                    })
                }
                check(latch.await(10, TimeUnit.SECONDS)) { "$method never answered" }
            } catch (t: Throwable) {
                failure.set(t)
            }
        }.also { it.start() }.join(15_000)
        failure.get()?.let { throw it }
        return answer.get()
    }

    /**
     * Lets the main thread run what it has queued, including what it queues while doing so: an
     * event is resolved on the main thread and posted again to be emitted.
     */
    private fun settle() {
        repeat(3) {
            Thread.sleep(20)
            val latch = CountDownLatch(1)
            Handler(Looper.getMainLooper()).post { latch.countDown() }
            check(latch.await(5, TimeUnit.SECONDS)) { "the main thread is stuck" }
        }
    }

    /** Mounting and unmounting happen on the platform thread in the app; do the same here. */
    private fun onMain(block: () -> Unit) {
        val latch = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        Handler(Looper.getMainLooper()).post {
            try {
                block()
            } catch (t: Throwable) {
                failure.set(t)
            } finally {
                latch.countDown()
            }
        }
        check(latch.await(10, TimeUnit.SECONDS)) { "the main thread is stuck" }
        failure.get()?.let { throw it }
    }

    private fun events(): List<Map<*, *>> = messenger.events.toList()

    /** `type` arrives as a string; only done, stopped and error end an id. */
    private fun ended(event: Map<*, *>): Boolean =
        (event["type"] as? String)?.let { TERMINAL.contains(it) } == true

    private fun endings(id: String): Int = events().count { it["id"] == id && ended(it) }

    private fun awaitEvent(id: String, type: String, timeoutMs: Long = 10_000): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (events().any { it["id"] == id && it["type"] == type }) return true
            Thread.sleep(20)
        }
        return false
    }

    fun testPlayOpensTheFileBeforeAnsweringSoTheCallerMayUnlinkIt() {
        val file = writeWav()
        val id = "fetched-1"
        try {
            assertEquals(true, call("play", mapOf("id" to id, "path" to file.path)))
            // What Dart does the moment play answers: the sentence is no longer needed on disk.
            assertTrue(file.delete())
            assertTrue("no start for $id: ${events()}", awaitEvent(id, "start"))
            assertTrue("no done for $id: ${events()}", awaitEvent(id, "done"))
            assertEquals(1, endings(id))
        } finally {
            file.delete()
        }
    }

    fun testStopEndsAnAcceptedSentenceOnceAndNoDoneFollows() {
        val file = writeWav(ms = 1500)
        val id = "fetched-2"
        try {
            assertEquals(true, call("play", mapOf("id" to id, "path" to file.path)))
            call("stop", null)
            assertTrue("no stopped for $id: ${events()}", awaitEvent(id, "stopped"))
            // A completion that was already on its way must not be a second ending.
            Thread.sleep(400)
            assertEquals(1, endings(id))
        } finally {
            file.delete()
        }
    }

    fun testAPathThatCannotBeOpenedAnswersFalseAndSaysNothing() {
        val id = "fetched-3"
        val absent = File(context.cacheDir, "absent.wav").path
        assertEquals(false, call("play", mapOf("id" to id, "path" to absent)))
        Thread.sleep(200)
        assertTrue(events().none { it["id"] == id })
    }

    /**
     * A refused play was never accepted, so it owes no ending. Dart retries the same sentence on
     * the phone's voice with the same id and that attempt must be able to end normally.
     */
    fun testARefusedPlayLeavesTheSameIdFreeForThePhonesVoice() {
        val id = "fallback-1"
        val absent = File(context.cacheDir, "absent-fallback.wav").path
        assertEquals(false, call("play", mapOf("id" to id, "path" to absent)))
        assertTrue("a refused play ended the id it refused", endings(id) == 0)

        val voice = FakeSynth()
        onMain { plugin.injected = voice }
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "the phone says it")))
        val token = voice.tokenFor("the phone says it")
        assertNotNull("the fallback was never queued", token)
        plugin.onUtterance(token, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertEquals(1, endings(id))
    }

    fun testTheEnginesOwnVoiceAnswersWhetherItCanSpeakAndEndsOnceIfAccepted() {
        val ready = call("ready", mapOf("language" to "zh-CN"))
        assertTrue("ready must answer a boolean, got $ready", ready is Boolean)
        val id = "phone-1"
        val accepted = call("speak", mapOf("id" to id, "text" to "你好", "pitch" to 1.12, "rate" to 1.0))
        // A device without a Chinese engine refuses; there is nothing further to check then.
        if (accepted != true) return
        // Accepted: from here on exactly one ending, whether done, stopped or error.
        val deadline = System.currentTimeMillis() + 30_000
        while (System.currentTimeMillis() < deadline && endings(id) == 0) {
            Thread.sleep(50)
        }
        assertEquals(1, endings(id))
        call("stop", null)
        Thread.sleep(300)
        assertEquals(1, endings(id))
    }

    fun testAMalformedSpeakIsRefusedRatherThanQueued() {
        assertEquals(false, call("speak", mapOf("id" to "bad-1")))
        assertTrue(events().none { it["id"] == "bad-1" })
    }

    fun testDetachSilencesTheClipWithoutALastEvent() {
        val file = writeWav(ms = 1500)
        val id = "fetched-4"
        try {
            assertEquals(true, call("play", mapOf("id" to id, "path" to file.path)))
            onMain { plugin.detach() }
            attached = false
            Thread.sleep(400)
            assertEquals(0, events().count { it["id"] == id && it["type"] == "done" })
        } finally {
            file.delete()
        }
    }

    /** The player is released on detach; a callback it already posted has no sentence to end. */
    fun testAPlayerCallbackArrivingAfterDetachSaysNothing() {
        val file = writeWav(ms = 1500)
        val id = "detached-player"
        try {
            assertEquals(true, call("play", mapOf("id" to id, "path" to file.path)))
            val player = plugin.currentClipPlayer()
            assertNotNull("play accepted without a player", player)
            onMain { plugin.detach() }
            attached = false
            plugin.onClipEvent(player!!, "done")
            plugin.onClipEvent(player, "error")
            settle()
            assertEquals(0, endings(id))
        } finally {
            file.delete()
        }
    }

    /**
     * Dart speaks the same sentence again after a stop, so the second request carries the same id.
     * Progress from the first must find its own request gone and stay silent.
     */
    fun testProgressFromAnEarlierRequestWithTheSameIdNeverTouchesTheNewerOne() {
        val voice = FakeSynth()
        plugin.injected = voice
        val id = "reused"
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "first")))
        val first = voice.tokenFor("first")
        assertNotNull("the engine was never asked to speak", first)
        call("stop", null)
        assertTrue(awaitEvent(id, "stopped"))
        assertEquals(1, endings(id))

        assertEquals(true, call("speak", mapOf("id" to id, "text" to "second")))
        val second = voice.tokenFor("second")
        assertNotNull(second)
        assertTrue("each accepted request needs its own token", first != second)

        // The engine reports on the request that is already over.
        plugin.onUtterance(first, VoicePlaybackPlugin.Kind.START)
        plugin.onUtterance(first, VoicePlaybackPlugin.Kind.DONE)
        plugin.onUtterance(first, VoicePlaybackPlugin.Kind.ERROR)
        settle()
        assertEquals("the old request spoke for the new one", 1, endings(id))
        assertEquals(0, events().count { it["id"] == id && it["type"] == "start" })

        // The request that is actually live still ends, once.
        plugin.onUtterance(second, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertEquals(2, endings(id))
    }

    /**
     * The engine answers its one-time start-up asynchronously. A plugin detached and mounted again
     * must not take the previous engine's answer as its own.
     */
    fun testAnEngineAnswerFromAPreviousMountDoesNotDecideTheNewOne() {
        val stale = plugin.currentGeneration()
        onMain {
            plugin.detach()
            plugin.attach(context, messenger)
        }

        // The old engine reports failure now; this mount has its own engine and its own state.
        onMain { plugin.settled(stale, false) }

        val voice = FakeSynth()
        onMain { plugin.injected = voice }
        assertEquals(
            "a stale start-up answer left the new mount unable to speak",
            true,
            call("speak", mapOf("id" to "phone-2", "text" to "hello")),
        )
        assertEquals(0, voice.shutdowns)
    }

    /**
     * The engine mounted before a detach can still report on a sentence whose id the new mount
     * speaks again. Only the new mount's token may end the new sentence.
     */
    fun testProgressFromBeforeADetachCannotEndTheSentenceReusedAfterIt() {
        val voice = FakeSynth()
        onMain { plugin.injected = voice }
        val id = "across-mounts"
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "before")))
        val before = voice.tokenFor("before")
        assertNotNull(before)

        onMain {
            plugin.detach()
            plugin.attach(context, messenger)
        }
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "after")))
        val after = voice.tokenFor("after")
        assertNotNull(after)
        assertTrue("each accepted request needs its own token", before != after)

        // The detached engine reports on its own request, which is over.
        plugin.onUtterance(before, VoicePlaybackPlugin.Kind.START)
        plugin.onUtterance(before, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertTrue("the detached engine ended the new sentence", endings(id) == 0)
        assertEquals(0, events().count { it["id"] == id && it["type"] == "start" })

        plugin.onUtterance(after, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertEquals(1, endings(id))
    }

    /**
     * A player already given up speaks for a sentence that is over. Its completion must be matched
     * against that player, not against the id the next sentence happens to reuse.
     */
    fun testACallbackFromThePreviousPlayerCannotEndTheSentenceThatReusedTheId() {
        val id = "replayed"
        val first = writeWav(ms = 1500)
        try {
            assertEquals(true, call("play", mapOf("id" to id, "path" to first.path)))
            val old = plugin.currentClipPlayer()
            assertNotNull("play accepted without a player", old)
            first.delete()
            call("stop", null)
            assertTrue(awaitEvent(id, "stopped"))

            val second = writeWav(ms = 1500)
            try {
                assertEquals(true, call("play", mapOf("id" to id, "path" to second.path)))
                plugin.onClipEvent(old!!, "done")
                settle()
                assertEquals(1, endings(id))
            } finally {
                second.delete()
            }
        } finally {
            first.delete()
        }
    }

    /**
     * A player already given up by a stop speaks for a sentence that is over: the callbacks that
     * were already on their way must not add a second ending, or a later one.
     */
    fun testACallbackFromTheStoppedPlayerSaysNothing() {
        val file = writeWav(ms = 1500)
        val id = "stopped-late"
        try {
            assertEquals(true, call("play", mapOf("id" to id, "path" to file.path)))
            val player = plugin.currentClipPlayer()
            assertNotNull("play accepted without a player", player)
            call("stop", null)
            assertTrue("no stopped for $id: ${events()}", awaitEvent(id, "stopped"))
            plugin.onClipEvent(player!!, "done")
            plugin.onClipEvent(player, "error")
            settle()
            assertEquals(1, endings(id))
            assertEquals(
                0,
                events().count { it["id"] == id && (it["type"] == "done" || it["type"] == "error") },
            )
        } finally {
            file.delete()
        }
    }

    /**
     * Dart can hand the same id to a second sentence while the first is still queued. The first
     * one's done must not end the id the second request still owns; only the last one ends it.
     */
    fun testASecondRequestForTheSameIdIsNotEndedByTheFirstOnesDone() {
        val voice = FakeSynth()
        onMain { plugin.injected = voice }
        val id = "still-queued"
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "first")))
        val first = voice.tokenFor("first")
        assertNotNull("the engine was never asked to speak", first)
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "second")))
        val second = voice.tokenFor("second")
        assertNotNull(second)
        assertTrue("each accepted request needs its own token", first != second)

        plugin.onUtterance(first, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertEquals("the first request ended an id the second still owns", 0, endings(id))

        plugin.onUtterance(second, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertEquals(1, endings(id))
    }

    /**
     * stop clears the accepted requests before it silences the engine. A done the engine was
     * already reporting must find its token gone and add no second ending.
     */
    fun testLateProgressFromAStoppedSpeakSaysNothing() {
        val voice = FakeSynth()
        onMain { plugin.injected = voice }
        val id = "speak-stopped"
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "spoken")))
        val token = voice.tokenFor("spoken")
        assertNotNull("the engine was never asked to speak", token)

        call("stop", null)
        assertTrue("no stopped for $id: ${events()}", awaitEvent(id, "stopped"))
        val before = events().size
        plugin.onUtterance(token, VoicePlaybackPlugin.Kind.START)
        plugin.onUtterance(token, VoicePlaybackPlugin.Kind.RANGE, 0, 2)
        plugin.onUtterance(token, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertEquals("a stopped request spoke again: ${events()}", before, events().size)
        assertEquals(1, endings(id))
    }

    /**
     * A terminal already resolved on the main thread is posted for delivery. If the plugin is
     * detached in between, that event belongs to the messenger that is gone and must not be sent;
     * a callback the old engine delivers after the detach is equally silent.
     */
    fun testADetachedMountSendsNothingEvenForWhatWasAlreadyQueued() {
        val voice = FakeSynth()
        onMain { plugin.injected = voice }
        val id = "detach-queued"
        assertEquals(true, call("speak", mapOf("id" to id, "text" to "spoken")))
        val token = voice.tokenFor("spoken")
        assertNotNull("the engine was never asked to speak", token)

        onMain {
            plugin.onUtterance(token, VoicePlaybackPlugin.Kind.DONE) // resolves and posts the event
            Handler(Looper.getMainLooper()).post { plugin.detach() } // runs before that event
        }
        settle()
        attached = false
        assertEquals(
            "an event queued before detach reached the old messenger: ${events()}",
            0,
            events().size,
        )

        plugin.onUtterance(token, VoicePlaybackPlugin.Kind.START)
        plugin.onUtterance(token, VoicePlaybackPlugin.Kind.DONE)
        settle()
        assertEquals(0, events().size)
    }

    /**
     * A prepare failure reaches the plugin through the player's error callback. The accepted request
     * ends exactly once; a second error and the completion the player may still deliver are silent.
     */
    fun testAPrepareFailureEndsTheAcceptedPlayExactlyOnce() {
        val file = writeWav(ms = 5000)
        val id = "prepare-failed"
        try {
            assertEquals(true, call("play", mapOf("id" to id, "path" to file.path)))
            val player = plugin.currentClipPlayer()
            assertNotNull("play accepted without a player", player)
            // MediaPlayer reports a source it cannot prepare this way, then may still complete.
            plugin.onClipEvent(player!!, "error")
            plugin.onClipEvent(player, "error")
            plugin.onClipEvent(player, "done")
            settle()
            assertEquals(1, endings(id))
            assertEquals(1, events().count { it["id"] == id && it["type"] == "error" })
        } finally {
            file.delete()
        }
    }

    /** Stands in for the phone's synthesizer so a test can say exactly when the engine reports. */
    private class FakeSynth : VoicePlaybackPlugin.Synth {
        private val spoken = Collections.synchronizedList(ArrayList<Pair<String, String>>())
        var shutdowns: Int = 0

        fun tokenFor(text: String): String? =
            spoken.toList().firstOrNull { it.first == text }?.second

        override fun setLanguage(locale: Locale): Int = 0

        override fun setPitch(pitch: Float) {}

        override fun setSpeechRate(rate: Float) {}

        override fun speak(text: String, token: String): Boolean {
            spoken.add(text to token)
            return true
        }

        override fun stop() {}

        override fun shutdown() {
            shutdowns++
        }
    }

    /** The Dart side: routes inbound calls to the plugin and keeps what it says back. */
    private class FakeMessenger : BinaryMessenger {
        val events: MutableList<Map<*, *>> = Collections.synchronizedList(ArrayList<Map<*, *>>())
        private val handlers = HashMap<String, BinaryMessenger.BinaryMessageHandler>()

        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            if (message == null) return
            // A duplicate so peeking at the call does not consume the buffer the channel decodes.
            val call = StandardMethodCodec.INSTANCE.decodeMethodCall(message.duplicate())
            if (call.method == "event") {
                (call.arguments as? Map<*, *>)?.let { events.add(it) }
                return
            }
            val handler = handlers[channel] ?: return
            handler.onMessage(message, object : BinaryMessenger.BinaryReply {
                override fun reply(reply: ByteBuffer?) {
                    callback?.reply(reply)
                }
            })
        }

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            if (handler == null) handlers.remove(channel) else handlers[channel] = handler
        }

        /** Without a reply the caller wants nothing back; the plugin always answers, so drop it. */
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
    }

    private companion object {
        val TERMINAL = setOf("done", "stopped", "error")
    }
}
