package com.kylian.dictation.cleanup

import com.kylian.dictation.api.ApiException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull

/** A language model that proposes a cleaned up version of what was said. */
interface CleanupModel {
    /** Whether to spend power on a passage that may not need it, or that the user may still be adding to. */
    val writesAhead: Boolean

    /** Returns once the model is loaded, or throws an [ApiException]. */
    suspend fun prepareCleanup()

    suspend fun cleanUp(passage: String): String
}

/**
 * Cleans up one dictation, passage by passage, while the user is still talking. When they are done, it only
 * waits for the [model] where something sounds like it needs a change, and never for long: the rest is typed
 * with only the fillers removed. [model] is null on phones without one.
 *
 * Every function must be called on [scope]'s thread.
 */
class LiveCleanup(
    private val scope: CoroutineScope,
    private val tone: Tone,
    private val capitals: Boolean,
    private val removesFillers: Boolean,
    private val model: CleanupModel?,
    vocabulary: suspend () -> List<String>,
) {
    private val names = scope.async {
        try {
            vocabulary()
        } catch (_: ApiException) {
            emptyList()
        }
    }

    /** Completed with whether the model can be used. */
    private var ready = prepare()

    /** By the letters of what was said, because Parakeet still changes its mind about punctuation. */
    private val passages = mutableMapOf<String, Deferred<String>>()
    private val oneAtATime = Mutex()

    private fun prepare(): Deferred<Boolean> = scope.async {
        try {
            model?.prepareCleanup()
            model != null
        } catch (_: ApiException) {
            false
        }
    }

    /** Starts on everything in [text] that is complete. After a pause that is all of it. */
    fun heard(text: String, paused: Boolean) {
        if (model == null) return
        val all = split(text)
        start(if (paused && model.writesAhead) all else all.dropLast(1), keep = all)
    }

    /**
     * The text to type for all that was said, into the field with these [surroundings]. [onText] gets the
     * beginning of it, as soon as that is certain.
     */
    suspend fun finish(text: String, surroundings: Surroundings?, onText: (String) -> Unit): String {
        val all = split(text)
        val names = names.await()

        fun write(passages: List<String>, isWhole: Boolean): String {
            val written = tone.apply(passages.joinToString(" "), names, capitals, isWhole)
            // Formal starts its sentences with a capital in every field.
            return if (surroundings == null) written else Capitals.fit(written, surroundings, tone != Tone.FORMAL, names)
        }
        val done = mutableListOf<String>()
        start(all, keep = all)
        withTimeoutOrNull(LIMIT_MS) {
            for (passage in all) {
                val cleaning = passages.getValue(keyOf(passage))
                // A model that is still loading can take seconds. Dictation without one does not wait either.
                val isWorthWaiting = ready.isCompleted && Edits.areLikely(passage)
                // Cancelled, so that the next one does not have to wait for it.
                if (!cleaning.isCompleted && !isWorthWaiting) cleaning.cancel()
                done += if (cleaning.isCancelled) passage else cleaning.await()
                if (done.size < all.size) onText(write(done, isWhole = false))
            }
        }
        stop()
        return write(done + all.drop(done.size), isWhole = true)
    }

    fun stop() {
        ready.cancel()
        passages.values.forEach { it.cancel() }
        passages.clear()
    }

    private fun split(text: String) = if (removesFillers) Passages.split(Fillers.remove(text)) else listOf(text)

    private fun keyOf(passage: String) = passage.filter(Char::isLetterOrDigit).lowercase()

    private fun start(wanted: List<String>, keep: List<String>) {
        val current = keep.map(::keyOf).toSet()
        passages.keys.filterNot(current::contains).forEach { passages.remove(it)?.cancel() }
        for (passage in wanted) passages.getOrPut(keyOf(passage)) { scope.async { cleanUp(passage) } }
    }

    private suspend fun cleanUp(passage: String): String {
        if (model == null) return passage
        val words = passage.count { it == ' ' } + 1
        val isWorthIt = if (Edits.areLikely(passage)) words >= SHORTEST_CORRECTED else words >= SHORTEST && model.writesAhead
        if (!isWorthIt || !ready.await()) return passage
        val proposed = try {
            oneAtATime.withLock { model.cleanUp(passage) }
        } catch (_: ApiException) {
            // It may have crashed, and then it has to load again.
            ready = prepare()
            return passage
        }
        return Edits.review(passage, proposed, names.await())
    }

    companion object {
        /** From the moment the user is done. A long sentence takes about two seconds. */
        const val LIMIT_MS = 4_000L

        /** Numbers of words. There is nothing to clean up in "What do you think?", but there is in "Two, no, three." */
        private const val SHORTEST = 5
        private const val SHORTEST_CORRECTED = 3
    }
}
