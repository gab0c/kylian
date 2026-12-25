package com.kylian.dictation.local

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

class LiveTranscriberTest {
    private fun ms(millis: Int) = millis * LiveTranscriber.SAMPLE_RATE / 1_000

    private fun tone(millis: Int, amplitude: Short): ShortArray = ShortArray(ms(millis)) { amplitude }

    private fun silence(millis: Int): ShortArray = ShortArray(ms(millis)) { 10 }

    private fun concat(vararg parts: ShortArray): ShortArray {
        val total = parts.sumOf { it.size }
        val out = ShortArray(total)
        var pos = 0
        for (p in parts) {
            p.copyInto(out, pos)
            pos += p.size
        }
        return out
    }

    /** Deterministic fake engine: each loud burst decodes to "word<amplitude>". */
    private class ToneDecoder : SpeechDecoder {
        val passLengths = mutableListOf<Int>()
        var warmUps = 0

        override fun warmUp() {
            warmUps++
        }

        override suspend fun decode(samples: ShortArray): List<Token> {
            passLengths += samples.size
            val words = mutableListOf<Triple<Int, Int, Short>>()
            for (i in samples.indices) {
                val s = samples[i]
                if (kotlin.math.abs(s.toInt()) >= 1_000) {
                    val prev = words.lastOrNull()
                    if (prev != null && i - prev.second < ms(60)) {
                        words[words.lastIndex] = Triple(prev.first, i, maxOf(prev.third, s))
                    } else {
                        words += Triple(i, i, s)
                    }
                }
            }
            val tokens = mutableListOf<Token>()
            for ((idx, w) in words.withIndex()) {
                val startCs = w.first * 100 / LiveTranscriber.SAMPLE_RATE
                val endCs = w.second * 100 / LiveTranscriber.SAMPLE_RATE
                tokens += Token(" w${w.third}", startCs, endCs, 0.95f)
                val next = words.getOrNull(idx + 1)
                if (next == null || next.first - w.second >= ms(1500)) {
                    tokens += Token(".", endCs, endCs, 0.99f)
                }
            }
            return tokens
        }

        private fun ms(millis: Int) = millis * LiveTranscriber.SAMPLE_RATE / 1_000
    }

    @Test
    fun streamsMultiSentenceSpeechAndJoinsPassesCleanly() = runBlocking {
        val decoder = ToneDecoder()
        val audio = concat(
            silence(400),
            tone(220, 2_000), silence(100), tone(220, 3_000), silence(100), tone(220, 4_000),
            silence(300), // triggers pause pass
            tone(220, 5_000), silence(100), tone(220, 6_000),
            silence(200),
        )
        val channel = Channel<ShortArray>(Channel.UNLIMITED)
        val job = async { LiveTranscriber.transcribe(decoder, channel) }
        val step = ms(40)
        var pos = 0
        while (pos < audio.size) {
            val end = minOf(pos + step, audio.size)
            channel.send(audio.copyOfRange(pos, end))
            delay(1)
            pos = end
        }
        channel.close()
        val text = job.await()
        assertEquals("w2000 w3000 w4000 w5000 w6000.", text)
        assertTrue("Expected streaming passes during speech", decoder.passLengths.size >= 2)
        assertTrue(decoder.warmUps >= 1)
    }

    @Test
    fun cancelsSlowSpeculativePassImmediatelyWhenAudioEnds() = runBlocking {
        val started = CompletableDeferred<Unit>()
        val cancelled = AtomicInteger(0)
        val calls = AtomicInteger(0)

        val decoder = object : SpeechDecoder {
            override fun warmUp() {}
            override suspend fun decode(samples: ShortArray): List<Token> {
                val n = calls.incrementAndGet()
                if (n == 1) {
                    started.complete(Unit)
                    try {
                        delay(10_000)
                    } catch (e: CancellationException) {
                        cancelled.incrementAndGet()
                        throw e
                    }
                }
                return listOf(Token(" Final", 10, 50, 0.99f), Token(" answer.", 55, 95, 0.99f))
            }
        }

        val channel = Channel<ShortArray>(Channel.UNLIMITED)
        var fakeTime = 1_000_000_000L
        val job = async { LiveTranscriber.transcribe(decoder, channel) { fakeTime } }

        // First phrase + pause triggers speculative pass 1.
        channel.send(concat(silence(400), tone(300, 3_000), silence(300)))
        started.await()

        // More speech arrives while pass 1 is still stuck, then user taps Done immediately.
        channel.send(concat(tone(400, 4_000), silence(100)))
        fakeTime += 10_000_000L // only 10 ms elapsed, so cancelling pass 1 beats waiting for it
        channel.close()

        assertEquals("Final answer.", job.await())
        assertEquals(1, cancelled.get())
    }

    @Test
    fun dropsMidSentenceFullStopButPreservesComma() {
        val opening = listOf(
            Token(" Please", 10, 30, 0.95f),
            Token(" do", 32, 45, 0.95f),
            Token(" not", 48, 65, 0.95f),
            Token(".", 65, 65, 0.95f),
        )
        val rest = listOf(Token(" send", 120, 150, 0.95f), Token(" it.", 155, 175, 0.95f))
        assertEquals(3, LiveTranscriber.wordsBefore(opening, rest))

        val withComma = listOf(
            Token(" Well", 10, 30, 0.95f),
            Token(",", 30, 30, 0.95f),
        )
        assertEquals(2, LiveTranscriber.wordsBefore(withComma, rest))
    }

    @Test
    fun pureSilenceThrowsNoSpeech() {
        val decoder = ToneDecoder()
        val channel = Channel<ShortArray>(Channel.UNLIMITED)
        channel.trySend(silence(1_000))
        channel.close()
        assertThrows(NoSpeechException::class.java) {
            runBlocking { LiveTranscriber.transcribe(decoder, channel) }
        }
    }
}
