package com.kylian.dictation.local

import com.kylian.dictation.api.ApiException
import com.kylian.dictation.api.DeliveryOutcome
import com.kylian.dictation.api.DictationMode
import com.kylian.dictation.api.DictationRequest
import com.kylian.dictation.audio.PcmBuffer
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class OnDeviceBackendTest {
    @Test
    fun streamsPcmAppliesDictionaryAndRecordsHistory() = runBlocking {
        val saved = mutableListOf<Pair<String, String>>()
        val deliveries = mutableListOf<Pair<String, DeliveryOutcome>>()
        val decoder = object : SpeechDecoder {
            override fun warmUp() {}
            override suspend fun decode(samples: ShortArray): List<Token> = listOf(
                Token(" Hello", 5, 30, 0.99f),
                Token(" Killian.", 35, 70, 0.99f),
            )
        }
        val backend = OnDeviceBackend(
            engine = decoder,
            isReady = { true },
            isCpuSupported = { true },
            vocabularySnapshot = { listOf("Kylian") },
            recordHistory = { raw, final ->
                saved += raw to final
                "local-1"
            },
            updateDelivery = { id, outcome -> deliveries += id to outcome },
            removeHistory = {},
        )

        val previews = mutableListOf<String>()
        val pcm = PcmBuffer()
        val task = async {
            backend.dictate(pcm, previews::add) { DictationRequest(DictationMode.STANDARD, "default", null) }
        }
        // Feed odd-sized chunks to verify leftover byte stitching works cleanly.
        val raw = ByteBuffer.allocate(16_000).order(ByteOrder.LITTLE_ENDIAN)
        repeat(8_000) { raw.putShort(2_000) }
        val bytes = raw.array()
        pcm.append(bytes.copyOfRange(0, 3_333), 3_333)
        delay(20)
        pcm.append(bytes.copyOfRange(3_333, bytes.size), bytes.size - 3_333)
        pcm.close()

        val result = task.await()
        assertEquals("local-1", result.id)
        assertEquals("Hello Kylian.", result.finalText)
        // The dictionary applies to the preview too, so words do not change when the text is inserted.
        assertEquals("Hello Kylian.", previews.last())
        assertEquals(listOf("Hello Killian." to "Hello Kylian."), saved)

        backend.reportDelivery("local-1", DeliveryOutcome.INSERTED)
        assertEquals(listOf("local-1" to DeliveryOutcome.INSERTED), deliveries)
    }

    @Test
    fun throwsModelNotReadyWhenMissingAndNoSpeechWhenSilent() {
        val silentDecoder = object : SpeechDecoder {
            override fun warmUp() {}
            override suspend fun decode(samples: ShortArray): List<Token> = emptyList()
        }
        val missing = OnDeviceBackend(
            engine = silentDecoder,
            isReady = { false },
            isCpuSupported = { true },
            vocabularySnapshot = { emptyList() },
            recordHistory = { _, _ -> "id" },
            updateDelivery = { _, _ -> },
            removeHistory = {},
        )
        assertThrows(ModelNotReadyException::class.java) {
            runBlocking {
                val buf = PcmBuffer().apply { close() }
                missing.dictate(buf) { DictationRequest(DictationMode.STANDARD, "default", null) }
            }
        }

        val ready = OnDeviceBackend(
            engine = silentDecoder,
            isReady = { true },
            isCpuSupported = { true },
            vocabularySnapshot = { emptyList() },
            recordHistory = { _, _ -> "id" },
            updateDelivery = { _, _ -> },
            removeHistory = {},
        )
        val err = assertThrows(ApiException::class.java) {
            runBlocking {
                val buf = PcmBuffer().apply {
                    append(ByteArray(3_200), 3_200)
                    close()
                }
                ready.dictate(buf) { DictationRequest(DictationMode.STANDARD, "default", null) }
            }
        }
        assertEquals("no_speech_detected", err.code)
    }
}
