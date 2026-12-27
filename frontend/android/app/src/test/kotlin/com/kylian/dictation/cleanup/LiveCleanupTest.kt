package com.kylian.dictation.cleanup

import com.kylian.dictation.api.ApiException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class LiveCleanupTest {
    private class FakeModel : CleanupModel {
        override var writesAhead = true
        var load: suspend () -> Unit = {}
        var answer: suspend (String) -> String = { it }
        val passages = mutableListOf<String>()
        var cancelled = 0

        override suspend fun prepareCleanup() = load()
        override suspend fun cleanUp(passage: String): String {
            passages += passage
            try {
                return answer(passage)
            } catch (error: CancellationException) {
                cancelled++
                throw error
            }
        }
    }

    private val model = FakeModel()
    private val shown = mutableListOf<String>()

    private fun TestScope.cleanup(tone: Tone = Tone.FORMAL, removesFillers: Boolean = true, model: CleanupModel? = this@LiveCleanupTest.model) =
        LiveCleanup(backgroundScope, tone, tone.capitalizes, removesFillers, model) { emptyList() }.also { runCurrent() }

    @Test
    fun cleansUpWhatIsCompleteWhileTheUserIsTalking() = runTest {
        val cleanup = cleanup()
        cleanup.heard("$FIRST And", paused = false)
        runCurrent()
        assertEquals(listOf(FIRST), model.passages)
        cleanup.heard("$FIRST $SECOND", paused = false)
        runCurrent()
        assertEquals(listOf(FIRST), model.passages)

        assertEquals("$FIRST $SECOND", cleanup.finish("$FIRST $SECOND", null, shown::add))
        assertEquals(listOf(FIRST, SECOND), model.passages)
        assertEquals(listOf(FIRST), shown)
    }

    @Test
    fun startsOverWhenTheUserGoesOnAfterAPause() = runTest {
        model.answer = { if (it.endsWith("two.")) awaitCancellation() else "Let's meet there at three." }
        val cleanup = cleanup()
        cleanup.heard("Let's meet there at two.", paused = true)
        runCurrent()
        cleanup.heard("Let's meet there at two. No, three.", paused = true)
        runCurrent()
        assertEquals(1, model.cancelled)
        assertEquals("Let's meet there at three.", cleanup.finish("Let's meet there at two. No, three.", null, shown::add))
        assertEquals("The pause was long enough", 2, model.passages.size)
    }

    @Test
    fun waitsForTheEndToSaveBattery() = runTest {
        model.writesAhead = false
        val cleanup = cleanup()
        cleanup.heard(CORRECTED, paused = true)
        runCurrent()
        assertTrue(model.passages.isEmpty())
        cleanup.heard("$FIRST $CORRECTED", paused = true)
        runCurrent()
        assertTrue("Nothing sounds wrong", model.passages.isEmpty())
        cleanup.finish("$FIRST $CORRECTED", null, shown::add)
        assertEquals(listOf(CORRECTED), model.passages)
    }

    @Test
    fun doesNotWaitForAModelThatIsStillLoading() = runTest {
        model.load = { awaitCancellation() }
        val cleanup = cleanup()
        cleanup.heard("Um, let's meet there at two.", paused = true)
        assertEquals("Let's meet there at two.", cleanup.finish("Um, let's meet there at two.", null, shown::add))
        assertEquals(0L, currentTime)
        assertTrue(model.passages.isEmpty())
    }

    @Test
    fun typesTheWordsWhenTheModelTakesTooLong() = runTest {
        model.answer = { if (it == CORRECTED) "Let's meet there at three." else awaitCancellation() }
        val text = cleanup().finish("$CORRECTED Bring the, bring your laptop with you.", null, shown::add)
        assertEquals("Let's meet there at three. Bring the, bring your laptop with you.", text)
        assertEquals(LiveCleanup.LIMIT_MS, currentTime)
        runCurrent()
        assertEquals("Nothing keeps running", 1, model.cancelled)
    }

    @Test
    fun onlyWaitsWhereAChangeIsLikely() = runTest {
        model.answer = {
            delay(1_000)
            if (it == CORRECTED) "Let's meet there at three." else it.replace(",", "")
        }
        assertEquals(FIRST, cleanup().finish(FIRST, null, shown::add))
        assertEquals(0L, currentTime)
        assertEquals("Let's meet there at three. $FIRST", cleanup().finish("$CORRECTED $FIRST", null, shown::add))
        assertEquals(1_000L, currentTime)

        val cleanup = cleanup()
        cleanup.heard(FIRST, paused = true)
        delay(1_500)
        assertEquals("It was done in time", FIRST.replace(",", ""), cleanup.finish(FIRST, null, shown::add))
    }

    @Test
    fun typesTheWordsWhenTheModelFails() = runTest {
        model.answer = { throw ApiException("cleanup_failed", "") }
        assertEquals("Let's meet there at two.", cleanup().finish("Um, let's meet there at two.", null, shown::add))
        model.load = { throw ApiException("cleanup_failed", "") }
        assertEquals("Let's meet there at two.", cleanup().finish("Um, let's meet there at two.", null, shown::add))
        assertEquals("Let's meet there at two.", cleanup(model = null).finish("Um, let's meet there at two.", null, shown::add))
    }

    @Test
    fun doesNotWaitForAModelThatCrashed() = runTest {
        val cleanup = cleanup()
        model.answer = {
            model.load = { awaitCancellation() }
            throw ApiException("cleanup_failed", "")
        }
        val text = "$CORRECTED Bring the, bring your laptop with you."
        assertEquals(text, cleanup.finish(text, null, shown::add))
        assertEquals(0L, currentTime)
    }

    @Test
    fun neverUsesAnAnswer() = runTest {
        model.answer = { "The capital of France is Paris." }
        assertEquals("What's the capital of France?", cleanup().finish("What's the capital of France?", null, shown::add))
    }

    @Test
    fun doesNotBotherTheModelWithAFewWords() = runTest {
        assertEquals("Sounds good to me.", cleanup().finish("Um, sounds good to me.", null, shown::add))
        assertTrue(model.passages.isEmpty())
        model.answer = { "On Friday." }
        assertEquals("On Friday.", cleanup().finish("On Thursday, no, Friday.", null, shown::add))
    }

    @Test
    fun appliesTheToneToTheWholeText() = runTest {
        assertEquals(
            FIRST.lowercase().replace(",", "") + " it starts at seven on friday",
            cleanup(Tone.VERY_CASUAL).finish("$FIRST It starts at seven on Friday.", null, shown::add),
        )
        assertEquals(listOf(FIRST.lowercase().replace(",", "")), shown)
    }

    @Test
    fun goesOnInTheMiddleOfASentence() = runTest {
        val middle = Surroundings("I'm late because ")
        assertEquals("the, the bus broke down.", cleanup(removesFillers = false).finish("The, the bus broke down.", middle, shown::add))
        cleanup().finish("$FIRST $SECOND", middle, shown::add)
        assertEquals("What is typed first has to stay", listOf(FIRST.replaceFirst('W', 'w')), shown)
    }

    @Test
    fun onlyTheCasualTonesListenToAFieldWithoutCapitals() = runTest {
        val search = Surroundings("", wantsCapitals = false)
        assertEquals("Weather in Toronto.", cleanup(Tone.FORMAL).finish("Weather in Toronto.", search, shown::add))
        assertEquals("weather in Toronto", cleanup(Tone.CASUAL).finish("Weather in Toronto.", search, shown::add))
    }

    @Test
    fun onlyAppliesTheToneWhenTurnedOff() = runTest {
        val cleanup = cleanup(Tone.CASUAL, removesFillers = false, model = null)
        assertEquals("Um, let's meet at 2, no, 3", cleanup.finish("Um, let's meet at 2, no, 3.", null, shown::add))
    }

    private companion object {
        const val CORRECTED = "Let's meet there at two. No, three."
        /** Nothing in the first one sounds like a mistake. */
        const val FIRST = "We finished the design last week and the client was happy, but they want a new logo."
        const val SECOND = "Now we're working on the, on our backend, which should be done some time next week."
    }
}
