package com.kylian.dictation.local

import com.kylian.dictation.api.ApiException
import com.kylian.dictation.api.DeliveryOutcome
import com.kylian.dictation.api.DictationBackend
import com.kylian.dictation.api.DictationRequest
import com.kylian.dictation.api.DictationResult
import com.kylian.dictation.api.Health
import com.kylian.dictation.audio.AudioFormat
import com.kylian.dictation.audio.PcmBuffer
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Runs Kylian's dictation pipeline completely on the phone: streams PCM chunks into [LiveTranscriber],
 * corrects spellings with the local dictionary, and persists local history.
 */
class OnDeviceBackend(
    private val engine: SpeechDecoder,
    private val isReady: () -> Boolean,
    private val isCpuSupported: () -> Boolean,
    private val vocabularySnapshot: suspend () -> List<String>,
    private val recordHistory: suspend (rawText: String, finalText: String) -> String,
    private val updateDelivery: suspend (id: String, outcome: DeliveryOutcome) -> Unit,
    private val removeHistory: suspend (id: String) -> Unit,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) : DictationBackend {

    override suspend fun health(): Health {
        val ready = isReady() && isCpuSupported()
        val state = if (ready) "ready" else "unavailable"
        return Health(mapOf("parakeet" to state, "model" to state))
    }

    override suspend fun dictate(
        audio: PcmBuffer,
        onPreview: (String) -> Unit,
        request: () -> DictationRequest,
    ): DictationResult {
        if (!isCpuSupported()) {
            throw EngineException("This phone’s processor isn’t supported for on-device dictation")
        }
        if (!isReady()) throw ModelNotReadyException()

        val terms = vocabularySnapshot()
        val rawText = try {
            transcribeStreaming(audio) { onPreview(VocabularyCorrector.apply(it, terms)) }
        } catch (_: NoSpeechException) {
            throw ApiException("no_speech_detected", "No speech detected")
        }

        // Preserve DictationBackend contract: read final request settings once audio is complete.
        request()

        val finalText = VocabularyCorrector.apply(rawText, terms)
        val id = recordHistory(rawText, finalText)
        return DictationResult(id = id, finalText = finalText, composeFailed = false)
    }

    override suspend fun reportDelivery(id: String, outcome: DeliveryOutcome) {
        updateDelivery(id, outcome)
    }

    override suspend fun deleteHistory(id: String) {
        removeHistory(id)
    }

    private suspend fun transcribeStreaming(audio: PcmBuffer, onText: (String) -> Unit): String = coroutineScope {
        val channel = Channel<ShortArray>(Channel.UNLIMITED)
        val reader = launch(ioDispatcher) {
            try {
                runInterruptible(ioDispatcher) {
                    val bytes = ByteArray(AudioFormat.SLICE_BYTES)
                    var offset = 0
                    var leftoverValid = false
                    var leftoverByte: Byte = 0
                    while (true) {
                        val count = audio.read(offset, bytes)
                        if (count < 0) break
                        offset += count
                        if (count == 0) continue

                        val totalBytes = count + if (leftoverValid) 1 else 0
                        val sampleCount = totalBytes / 2
                        if (sampleCount > 0) {
                            val samples = ShortArray(sampleCount)
                            var src = 0
                            var dst = 0
                            if (leftoverValid) {
                                val lo = leftoverByte.toInt() and 0xFF
                                val hi = bytes[0].toInt()
                                samples[dst++] = ((hi shl 8) or lo).toShort()
                                src = 1
                                leftoverValid = false
                            }
                            val remainingBytes = count - src
                            val pairs = remainingBytes / 2
                            if (pairs > 0) {
                                ByteBuffer.wrap(bytes, src, pairs * 2)
                                    .order(ByteOrder.LITTLE_ENDIAN)
                                    .asShortBuffer()
                                    .get(samples, dst, pairs)
                                src += pairs * 2
                            }
                            if (src < count) {
                                leftoverByte = bytes[src]
                                leftoverValid = true
                            }
                            channel.trySend(samples)
                        } else if (!leftoverValid) {
                            leftoverByte = bytes[0]
                            leftoverValid = true
                        }
                    }
                }
            } finally {
                channel.close()
            }
        }
        try {
            LiveTranscriber.transcribe(engine, channel, audio.userDone, onText)
        } finally {
            reader.cancel()
            channel.close()
        }
    }
}
