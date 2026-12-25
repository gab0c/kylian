package com.kylian.dictation.local

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.selects.select
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * Transcribes a dictation while the user is still speaking.
 *
 * Mirrors Kylian's live-transcription algorithm: every pause in speech, or every few seconds
 * without one, starts a Parakeet pass covering new speech plus a small overlap. Passes are spliced
 * where neighboring words agree in text and timestamp, and optional passes recover skipped opening
 * phrases or uncertain single words. When recording ends, any superseded in-flight pass is
 * cancelled immediately so the native engine aborts and serves the final pass right away.
 */
object LiveTranscriber {
    const val SAMPLE_RATE = 16_000
    internal const val SLICE = SAMPLE_RATE / 50 // 20 ms
    private const val PAUSE_SLICES = 8
    private const val MARGIN_SLICES = 7
    private const val SURE = 0.8f
    private const val MAX_LONE_SLICES = 60
    private const val TIGHT_MARGIN_SLICES = 1
    private const val LEVEL_HISTORY_SLICES = 30 * 50
    private const val MIN_CONTRAST_DB = 12.0f

    private const val MAX_WAIT_SLICES = 4 * 50
    private const val OVERLAP_CS = 150
    private const val GAP_SEARCH_CS = 200
    private const val EDGE_CS = 120
    private const val TIME_TOLERANCE_CS = 30
    private const val LONG_SILENCE_CS = 300
    private const val MAX_RETRIES = 2
    private const val MAX_REPEAT_CS = 2_000

    private const val OPENING_SLICES = 20
    private const val OPENING_DB = 10.0f

    internal sealed interface Purpose {
        data class NewSpeech(val tight: IntRange?) : Purpose
        data object Opening : Purpose
        data object SecondOpinion : Purpose
    }

    internal data class Pass(
        /** Half-open sample range `[start, endExclusive)` passed to the engine. */
        val start: Int,
        val endExclusive: Int,
        /** Sample index up to which all prior speech is accounted for once accepted. */
        val heard: Int,
        val purpose: Purpose,
    ) {
        val sampleCount: Int get() = (endExclusive - start).coerceAtLeast(0)

        /** Seconds of audio plus fixed per-pass overhead to judge whether waiting beats restarting. */
        fun work(): Double = sampleCount.toDouble() / SAMPLE_RATE + 0.5
    }

    private class Running(
        val pass: Pass,
        val startedNanos: Long,
        val deferred: Deferred<List<Token>>,
    )

    suspend fun transcribe(
        decoder: SpeechDecoder,
        audio: ReceiveChannel<ShortArray>,
        clockNanos: () -> Long = System::nanoTime,
    ): String = coroutineScope {
        decoder.warmUp()
        val dictation = Dictation()
        var running: Running? = null
        var audioClosed = false
        var pace = 0.2

        fun launchPass(pass: Pass): Running {
            val slice = dictation.copySamples(pass.start, pass.endExclusive)
            val deferred = async {
                try {
                    decoder.decode(slice)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    when (pass.purpose) {
                        is Purpose.NewSpeech -> throw error
                        Purpose.Opening, Purpose.SecondOpinion -> emptyList()
                    }
                }
            }
            return Running(pass, clockNanos(), deferred)
        }

        try {
            while (!audioClosed) {
                val active = running
                if (active == null) {
                    val result = audio.receiveCatching()
                    val chunk = result.getOrNull()
                    if (chunk == null) {
                        audioClosed = true
                    } else {
                        dictation.push(chunk)
                    }
                } else {
                    select<Unit> {
                        audio.onReceiveCatching { result ->
                            val chunk = result.getOrNull()
                            if (chunk == null) {
                                audioClosed = true
                            } else {
                                dictation.push(chunk)
                            }
                        }
                        active.deferred.onAwait { tokens ->
                            running = null
                            val elapsed = ((clockNanos() - active.startedNanos).coerceAtLeast(1L)) / 1_000_000_000.0
                            pace = elapsed / active.pass.work()
                            dictation.accept(active.pass, tokens)
                        }
                    }
                }

                if (!audioClosed && running == null) {
                    val next = dictation.nextPass()?.takeIf { it.purpose != Purpose.SecondOpinion || !audioClosed }
                    if (next != null) {
                        running = launchPass(next)
                    }
                }
                if (!audioClosed) {
                    val covered = running?.pass?.heard ?: dictation.heard
                    if (dictation.unheardSpeech(covered) != null) {
                        decoder.warmUp()
                    }
                }
            }

            // All audio has arrived. Cancel an in-flight pass if restarting with all remaining audio is faster.
            running?.let { active ->
                val elapsed = ((clockNanos() - active.startedNanos).coerceAtLeast(0L)) / 1_000_000_000.0
                val remaining = active.pass.work() * pace - elapsed
                val saved = (active.pass.heard - dictation.heard).toDouble() / SAMPLE_RATE * pace
                val unwanted = when (active.pass.purpose) {
                    is Purpose.NewSpeech -> dictation.speechAfter(active.pass.heard) && remaining > saved
                    Purpose.Opening -> false
                    Purpose.SecondOpinion -> true
                }
                if (unwanted) {
                    active.deferred.cancel()
                    running = null
                }
            }

            while (true) {
                val active = running?.also { running = null }
                    ?: dictation.lastPass()?.let(::launchPass)
                    ?: break
                val tokens = active.deferred.await()
                dictation.accept(active.pass, tokens)
            }

            val finalText = dictation.text()
            if (finalText.isEmpty()) throw NoSpeechException()
            finalText
        } finally {
            running?.deferred?.cancel()
        }
    }

    internal class Dictation {
        private var samples = ShortArray(SAMPLE_RATE * 4)
        private var sampleCount = 0
        private var levels = FloatArray(256)
        private var levelCount = 0
        private var threshold: Float? = null
        private val tokens = mutableListOf<Token>()
        var heard: Int = 0
            private set
        private var extra: Pass? = null
        private var retries: Int = 0

        fun copySamples(start: Int, endExclusive: Int): ShortArray {
            val s = start.coerceIn(0, sampleCount)
            val e = endExclusive.coerceIn(s, sampleCount)
            return samples.copyOfRange(s, e)
        }

        fun push(chunk: ShortArray) {
            if (chunk.isEmpty()) return
            val needed = sampleCount + chunk.size
            if (needed > samples.size) {
                samples = samples.copyOf(max(samples.size * 2, needed))
            }
            chunk.copyInto(samples, sampleCount)
            sampleCount = needed

            while ((levelCount + 1) * SLICE <= sampleCount) {
                val sliceStart = levelCount * SLICE
                appendLevel(sliceLevel(samples, sliceStart, SLICE))
            }

            threshold = currentThreshold() ?: threshold
            if (extra?.purpose == Purpose.SecondOpinion && unheardSpeech(heard) != null) {
                extra = null
            }
        }

        private fun appendLevel(value: Float) {
            if (levelCount == levels.size) {
                levels = levels.copyOf(levels.size * 2)
            }
            levels[levelCount++] = value
        }

        private fun currentThreshold(): Float? {
            if (levelCount == 0) return null
            val start = max(0, levelCount - LEVEL_HISTORY_SLICES)
            val recent = levels.copyOfRange(start, levelCount)
            recent.sort()
            val background = recent[recent.size / 10]
            val speech = recent[recent.size * 98 / 100]
            return if (speech - background >= MIN_CONTRAST_DB) {
                max(background + 5.0f, speech - 50.0f)
            } else {
                null
            }
        }

        private fun speechFrom(sample: Int, thresh: Float): Pair<Int, Int>? {
            val window = 8
            val loudNeeded = 4
            val firstSlice = if (sample <= 0) 0 else (sample + SLICE - 1) / SLICE
            if (firstSlice >= levelCount) return null
            var foundFirst = -1
            var foundLast = -1
            var loud = 0
            val count = levelCount - firstSlice
            for (index in 0 until count) {
                val lvl = levels[firstSlice + index]
                if (lvl > thresh) loud++
                if (index >= window && levels[firstSlice + index - window] > thresh) loud--
                if (loud >= loudNeeded && lvl > thresh) {
                    if (foundFirst < 0) {
                        val winStart = max(0, index + 1 - window)
                        var s = index
                        for (i in winStart..index) {
                            if (levels[firstSlice + i] > thresh) {
                                s = i
                                break
                            }
                        }
                        foundFirst = firstSlice + s
                    }
                    foundLast = firstSlice + index
                }
            }
            return if (foundFirst >= 0) foundFirst to foundLast else null
        }

        fun speechAfter(sample: Int): Boolean {
            val t = threshold
            return if (t != null) speechFrom(sample, t) != null else sampleCount > sample
        }

        fun unheardSpeech(sample: Int): Pair<Int, Int>? {
            val t = threshold ?: return null
            return speechFrom(sample, t)
        }

        fun nextPass(): Pass? {
            extra?.let { return it }
            val (first, last) = unheardSpeech(heard) ?: return null
            val paused = (levelCount - 1 - last) >= PAUSE_SLICES
            val overdue = (levelCount - first) >= MAX_WAIT_SLICES
            return if (paused || overdue) buildPass(first, last) else null
        }

        fun lastPass(): Pass? {
            extra?.takeIf { it.purpose == Purpose.Opening }?.let { return it }
            if (heard > 0 && !speechAfter(heard)) return null
            val speech = unheardSpeech(heard)
            if (speech != null) return buildPass(speech.first, speech.second)
            return if (sampleCount > heard) {
                Pass(0, sampleCount, sampleCount, Purpose.NewSpeech(null))
            } else {
                null
            }
        }

        private fun buildPass(first: Int, last: Int): Pass {
            val end = min((last + 1 + MARGIN_SLICES) * SLICE, sampleCount)
            val fresh = max(0, first - MARGIN_SLICES) * SLICE
            val lone = heard == 0 && (last - first) < MAX_LONE_SLICES
            val tight = if (lone) {
                val tightStart = max(0, first - TIGHT_MARGIN_SLICES) * SLICE
                val tightEnd = min((last + 1 + TIGHT_MARGIN_SLICES) * SLICE, sampleCount)
                tightStart until tightEnd
            } else {
                null
            }
            return Pass(
                start = overlapStart(fresh),
                endExclusive = end,
                heard = (last + 1) * SLICE,
                purpose = Purpose.NewSpeech(tight),
            )
        }

        private fun overlapStart(fresh: Int): Int {
            val latest = tokens.lastOrNull()
            if (latest == null) {
                val since = if (heard == 0) 0 else MAX_REPEAT_CS
                return max(0, fresh - toSample(since))
            }
            val t = threshold
            val silent = !(t != null && speechFrom(toSample(latest.endCs + 50), t)?.let { (first, _) ->
                max(0, first - MARGIN_SLICES) * SLICE < fresh
            } == true)
            val since = if (silent) LONG_SILENCE_CS else MAX_REPEAT_CS
            if (fresh >= toSample(latest.endCs + since) && retries == 0) {
                return fresh
            }
            val start = beginning()
            val overlap = OVERLAP_CS shl (2 * retries)
            if (latest.endCs < overlap) return start
            val target = latest.endCs - overlap
            val earliest = max(0, target - GAP_SEARCH_CS)

            var bestGapStart = -1
            var bestGapEnd = -1
            var bestGapLen = -1
            for (index in 1 until tokens.size) {
                if (!tokens[index].isWordStart) continue
                val gapStart = tokens[index - 1].endCs
                val gapEnd = tokens[index].startCs
                if (gapStart <= target && gapEnd >= earliest) {
                    val clippedStart = max(gapStart, earliest)
                    val len = gapEnd - clippedStart
                    if (len >= bestGapLen) {
                        bestGapLen = len
                        bestGapStart = clippedStart
                        bestGapEnd = gapEnd
                    }
                }
            }
            return if (bestGapLen >= 0) {
                max(quietest(bestGapStart, bestGapEnd), start)
            } else {
                start
            }
        }

        private fun skippedOpening(fromSample: Int): Pass? {
            val ws = words(tokens)
            if (ws.size < 2) return null
            val firstSample = toSample(ws[0].startCs)
            val from = max(fromSample, beginning())
            val beforeStart = from / SLICE
            val firstSlice = firstSample / SLICE
            val heardSlice = heard / SLICE
            if (beforeStart >= firstSlice || firstSlice > levelCount || heardSlice > levelCount || firstSlice >= heardSlice) {
                return null
            }
            var sum = 0.0
            for (i in firstSlice until heardSlice) sum += levels[i]
            val loudness = (sum / (heardSlice - firstSlice)).toFloat()
            var loudCount = 0
            for (i in beforeStart until firstSlice) {
                if (levels[i] > loudness - OPENING_DB) loudCount++
            }
            return if (loudCount >= OPENING_SLICES) {
                Pass(from, firstSample, heard, Purpose.Opening)
            } else {
                null
            }
        }

        private fun beginning(): Int {
            val first = tokens.firstOrNull() ?: return 0
            return toSample(max(0, first.startCs - LONG_SILENCE_CS)) / SLICE * SLICE
        }

        private fun quietest(gapStartCs: Int, gapEndCs: Int): Int {
            if (levelCount == 0) return 0
            val from = (toSample(gapStartCs) / SLICE).coerceIn(0, levelCount - 1)
            val to = (toSample(gapEndCs) / SLICE).coerceIn(from, levelCount - 1)
            var minIndex = from
            var minLevel = levels[from]
            for (i in (from + 1)..to) {
                if (levels[i] < minLevel) {
                    minLevel = levels[i]
                    minIndex = i
                }
            }
            return minIndex * SLICE
        }

        fun accept(pass: Pass, rawTokens: List<Token>) {
            val offset = pass.start * 100 / SAMPLE_RATE
            val shifted = rawTokens.map { it.copy(startCs = it.startCs + offset, endCs = it.endCs + offset) }
            val previousExtra = extra
            extra = null

            val tight = when (val p = pass.purpose) {
                is Purpose.NewSpeech -> p.tight
                Purpose.Opening -> {
                    val end = wordsBefore(shifted, tokens)
                    tokens.addAll(0, shifted.subList(0, end))
                    return
                }
                Purpose.SecondOpinion -> {
                    if (previousExtra != null && certainty(shifted) > certainty(tokens)) {
                        tokens.clear()
                        tokens.addAll(shifted)
                    }
                    return
                }
            }

            val firstWords = tokens.isEmpty()
            val whole = pass.start <= beginning()
            val joined = splice(shifted, offset, whole)
            if (joined == null) {
                retries++
                return
            }
            val (keep, skip) = joined
            if (keep < tokens.size) tokens.subList(keep, tokens.size).clear()
            if (skip < shifted.size) tokens.addAll(shifted.subList(skip, shifted.size))

            retries = 0
            heard = pass.heard
            if (firstWords && tokens.isNotEmpty()) {
                val doubtful = tight?.takeIf { certainty(tokens) < SURE && unheardSpeech(heard) == null }
                extra = skippedOpening(pass.start)
                    ?: doubtful?.let { Pass(it.first, it.last + 1, heard, Purpose.SecondOpinion) }
            }
        }

        private fun splice(later: List<Token>, offset: Int, whole: Boolean): Pair<Int, Int>? {
            val all = tokens.size
            val lastTry = retries >= MAX_RETRIES
            val latest = tokens.lastOrNull()?.endCs ?: return 0 to 0
            if (later.isEmpty()) {
                val enough = whole || lastTry || latest + MAX_REPEAT_CS <= offset
                return if (enough) all to 0 else null
            }
            if (latest <= offset) return all to 0

            val (keep, skip) = if (whole) {
                val heardBefore = wordsBefore(tokens, later)
                val phrase = words(tokens.subList(0, heardBefore)).size >= 3
                (if (phrase) heardBefore else 0) to 0
            } else {
                var start = 0
                while (start < tokens.size && tokens[start].endCs <= offset) start++
                val clean = lastTry || silentBefore(start)
                joint(tokens, later) ?: if (clean) start to 0 else return null
            }

            return if (!skipsWords(tokens.subList(keep, tokens.size), later.subList(skip, later.size))) {
                keep to skip
            } else {
                val keepEnd = words(tokens).lastOrNull()?.end ?: all
                val nextIdx = later.indexOfFirst { it.isWordStart && it.startCs >= latest }
                    .let { if (it < 0) later.size else it }
                keepEnd to nextIdx
            }
        }

        private fun silentBefore(tokenIndex: Int): Boolean {
            if (tokenIndex <= 0 || tokenIndex >= tokens.size) return false
            return tokens[tokenIndex].startCs >= tokens[tokenIndex - 1].endCs + LONG_SILENCE_CS
        }

        fun text(): String = buildString {
            for (token in tokens) append(token.text)
        }.trim()
    }

    private data class Word(
        val letters: String,
        val startCs: Int,
        val start: Int,
        val end: Int,
    )

    private fun certainty(tokens: List<Token>): Float {
        var product = 1.0
        var count = 0
        for (token in tokens) {
            if (token.text.any(Char::isLetterOrDigit)) {
                product *= token.probability.toDouble().coerceAtLeast(0.0)
                count++
            }
        }
        return if (count == 0) 0.0f else product.pow(1.0 / count).toFloat()
    }

    private fun words(tokens: List<Token>): List<Word> {
        val out = mutableListOf<Word>()
        var currentLetters: StringBuilder? = null
        var currentStartCs = 0
        var currentStart = 0
        var currentEnd = 0

        fun flush() {
            val sb = currentLetters ?: return
            if (sb.isNotEmpty()) {
                out.add(Word(sb.toString(), currentStartCs, currentStart, currentEnd))
            }
            currentLetters = null
        }

        for (index in tokens.indices) {
            val token = tokens[index]
            if (token.isWordStart || currentLetters == null) {
                flush()
                currentLetters = StringBuilder()
                currentStartCs = token.startCs
                currentStart = index
                currentEnd = index
            }
            val letters = buildString {
                for (ch in token.text) {
                    if (ch.isLetterOrDigit()) append(ch.lowercaseChar())
                }
            }
            if (letters.isNotEmpty()) {
                currentLetters!!.append(letters)
                currentEnd = index + 1
            }
        }
        flush()
        return out
    }

    internal fun wordsBefore(tokens: List<Token>, later: List<Token>): Int {
        val sameWordCs = 50
        val anyWordCs = 36
        val earlier = words(tokens)
        val next = words(later).firstOrNull() ?: return tokens.size
        val initial = later.firstNotNullOfOrNull { tok -> tok.text.firstOrNull(Char::isLetterOrDigit) }
            ?: return tokens.size

        val same = earlier
            .filter { it.letters == next.letters && abs(it.startCs - next.startCs) <= sameWordCs }
            .minByOrNull { abs(it.startCs - next.startCs) }

        val limit = if (same != null) 1 else anyWordCs
        val reached = earlier.firstOrNull { max(0, next.startCs - it.startCs) < limit }
        val keep = listOfNotNull(same?.start, reached?.start).minOrNull() ?: tokens.size

        val last = earlier.lastOrNull { it.end <= keep }
        if (last != null && initial.isLowerCase()) {
            val trailingPunct = tokens.subList(last.end, keep)
            if (trailingPunct.all { tok -> tok.text.all { it in ".!?…" } }) {
                return last.end
            }
        }
        return keep
    }

    private fun joint(earlierTokens: List<Token>, laterTokens: List<Token>): Pair<Int, Int>? {
        val latestEnd = earlierTokens.lastOrNull()?.endCs ?: return null
        val target = max(0, latestEnd - EDGE_CS)
        val earlier = words(earlierTokens)
        val later = words(laterTokens)
        if (earlier.size < 2 || later.size < 2) return null

        fun same(a: Word, b: Word) = a.letters == b.letters && abs(a.startCs - b.startCs) <= TIME_TOLERANCE_CS

        var bestKey1 = Int.MAX_VALUE
        var bestKey2 = Int.MAX_VALUE
        var bestResult: Pair<Int, Int>? = null
        for (i in 0 until earlier.size - 1) {
            val a0 = earlier[i]
            val a1 = earlier[i + 1]
            for (j in 0 until later.size - 1) {
                val b0 = later[j]
                val b1 = later[j + 1]
                if (same(a0, b0) && same(a1, b1)) {
                    val key1 = abs(a1.startCs - target)
                    val key2 = abs(a0.startCs - b0.startCs) + abs(a1.startCs - b1.startCs)
                    if (key1 < bestKey1 || (key1 == bestKey1 && key2 < bestKey2)) {
                        bestKey1 = key1
                        bestKey2 = key2
                        bestResult = a1.end to b1.end
                    }
                }
            }
        }
        return bestResult
    }

    private fun skipsWords(earlierTokens: List<Token>, laterTokens: List<Token>): Boolean {
        val several = 4
        val nearbyCs = 50
        val later = words(laterTokens)
        var missing = 0
        for (word in words(earlierTokens)) {
            val hasNear = later.any { abs(it.startCs - word.startCs) <= nearbyCs }
            missing = if (hasNear) 0 else missing + 1
            if (missing >= several) return true
        }
        return false
    }

    private fun toSample(cs: Int): Int = cs * SAMPLE_RATE / 100

    private fun sliceLevel(samples: ShortArray, offset: Int, count: Int): Float {
        var energy = 0.0
        for (i in offset until offset + count) {
            val s = samples[i].toDouble()
            energy += s * s
        }
        val mean = energy / count / (32_768.0 * 32_768.0)
        return (10.0 * log10(max(mean, 1e-10))).toFloat()
    }
}
