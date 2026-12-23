package com.kylian.dictation.api

import com.kylian.dictation.api.ServerAddress.Problem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ServerAddressTest {
    private fun problemWith(input: String) =
        assertThrows(ServerAddress.InvalidAddress::class.java) { ServerAddress.parse(input) }.problem

    @Test
    fun picksTheRightSchemeWhenNoneIsTyped() {
        assertEquals("https://laptop.tail1234.ts.net", ServerAddress.parse("laptop.tail1234.ts.net").url)
        assertEquals("http://laptop.tail1234.ts.net:8787", ServerAddress.parse("laptop.tail1234.ts.net:8787").url)
        assertEquals("http://192.168.1.20:8787", ServerAddress.parse(" 192.168.1.20:8787/ ").url)
        assertEquals("https://kylian.example.com", ServerAddress.parse("kylian.example.com").url)
    }

    @Test
    fun keepsAPathPrefix() {
        assertEquals("https://laptop.tail1234.ts.net/kylian", ServerAddress.parse("https://Laptop.tail1234.ts.net/kylian/").url)
    }

    @Test
    fun refusesToSendSpeechUnencryptedAcrossTheInternet() {
        assertEquals(Problem.INSECURE, problemWith("http://kylian.example.com"))
        assertEquals(Problem.INSECURE, problemWith("http://8.8.8.8:8787"))
        // Looks private, but the real host is example.com.
        assertEquals(Problem.INSECURE, problemWith("http://192.168.1.20.example.com"))
        assertEquals(Problem.INVALID, problemWith("http://127.0.0.1@example.com"))
    }

    @Test
    fun rejectsWhatIsNotAServer() {
        listOf("", "   ", "ftp://laptop", "https://", "not an address", "https://laptop?x=1", "laptop:99999").forEach {
            assertEquals(it, Problem.INVALID, problemWith(it))
        }
    }

    @Test
    fun asksForLocalNetworkAccessOnlyOnTheLan() {
        assertTrue(ServerAddress.parse("http://192.168.1.20:8787").isOnLocalNetwork())
        assertTrue(ServerAddress.parse("http://laptop.local:8787").isOnLocalNetwork())
        assertFalse(ServerAddress.parse("http://100.100.1.2:8787").isOnLocalNetwork())
        assertFalse(ServerAddress.parse("http://127.0.0.1:8787").isOnLocalNetwork())
        assertFalse(ServerAddress.parse("http://[::1]:8787").isOnLocalNetwork())
    }
}
