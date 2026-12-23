package com.kylian.dictation.session

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TextJoinerTest {
    private fun join(before: String?, text: String, after: String? = "", multiLine: Boolean = true) =
        TextJoiner.join(before, text, after, multiLine)

    @Test
    fun separatesDictationFromTheWordsAroundIt() {
        assertEquals(" and more.", join("Hello", "and more."))
        assertEquals(" And more.", join("Hello.", "And more."))
        assertEquals("big ", join("a ", "big", after = "dog"))
        assertEquals(" ¿Cómo estás?", join("Hola.", "¿Cómo estás?"))
    }

    @Test
    fun addsNothingWhereASpaceWouldBeWrong() {
        assertEquals("Hello", join("", "Hello"))
        assertEquals("Hello", join(null, "Hello", after = null))
        assertEquals("hello", join("(", "hello", after = ")"))
        assertEquals("Hello", join("line\n", "Hello"))
        assertEquals("Cómo", join("¿", "Cómo"))
        assertEquals("世界", join("你好", "世界"))
    }

    @Test
    fun noticesWhenTheFieldDidNotTakeTheText() {
        assertTrue(TextJoiner.wasInserted(" and more.", "o", "Hello and more."))
        assertTrue(TextJoiner.wasInserted("- milk\n- eggs", "", "• milk • eggs "))
        // Terminals and some web editors never show their text.
        assertTrue(TextJoiner.wasInserted("Hello", "", ""))
        assertTrue(TextJoiner.wasInserted("Hello", null, null))
        // The field went away, or is full.
        assertFalse(TextJoiner.wasInserted("Hello", "x", null))
        assertFalse(TextJoiner.wasInserted(" and more.", "o", "Hello"))
        assertFalse(TextJoiner.wasInserted(" No.", "y", "Notes due today"))
    }

    @Test
    fun keepsListsOnlyWhereTheFieldHasLines() {
        assertEquals("- milk\n- eggs", join("", "- milk\n- eggs"))
        assertEquals("- milk - eggs", join("", "- milk\n- eggs", multiLine = false))
    }
}
