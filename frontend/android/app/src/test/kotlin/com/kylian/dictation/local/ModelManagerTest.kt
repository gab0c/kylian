package com.kylian.dictation.local

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.io.path.createTempDirectory

class ModelManagerTest {
    @Test
    fun refusesDownloadWhenDiskSpaceIsInsufficient() = runBlocking {
        val dir = createTempDirectory("kylian-model-space").toFile()
        try {
            val manager = ModelManager(
                modelsDir = dir,
                scope = this,
                ioDispatcher = Dispatchers.IO,
                availableBytes = { 10_000_000L },
            )
            manager.startDownload(ParakeetModel.ULTRA)
            repeat(50) {
                if (manager.downloadState.value is ModelDownloadState.Failed) return@repeat
                delay(20)
            }
            assertEquals(
                ModelDownloadState.Failed(ParakeetModel.ULTRA.id, DownloadError.NO_SPACE),
                manager.downloadState.value,
            )
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun detectsChecksumMismatchAndDeletesCorruptPartFile() = runBlocking {
        val dir = createTempDirectory("kylian-model-corrupt").toFile()
        val server = ServerSocket(0, 5, InetAddress.getLoopbackAddress())
        try {
            val serverJob = launch(Dispatchers.IO) {
                server.accept().use { socket ->
                    val input = socket.getInputStream().bufferedReader()
                    while (true) {
                        val line = input.readLine() ?: break
                        if (line.isEmpty()) break
                    }
                    val body = ByteArray(16) { 7 }
                    socket.getOutputStream().apply {
                        write("HTTP/1.1 200 OK\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n".toByteArray())
                        write(body)
                        flush()
                    }
                }
            }
            val manager = ModelManager(
                modelsDir = dir,
                scope = this,
                ioDispatcher = Dispatchers.IO,
                allowLoopbackHttp = true,
                availableBytes = { 2_000_000_000L },
                openConnection = { _ ->
                    java.net.URL("http://127.0.0.1:${server.localPort}/model.bin").openConnection() as java.net.HttpURLConnection
                },
            )
            manager.startDownload(ParakeetModel.ULTRA)
            repeat(100) {
                if (manager.downloadState.value is ModelDownloadState.Failed) return@repeat
                delay(20)
            }
            serverJob.join()
            assertEquals(
                ModelDownloadState.Failed(ParakeetModel.ULTRA.id, DownloadError.VERIFICATION_FAILED),
                manager.downloadState.value,
            )
            assertFalse(File(dir, "${ParakeetModel.ULTRA.fileName}.part").exists())
            assertFalse(manager.isInstalled(ParakeetModel.ULTRA))
        } finally {
            server.close()
            dir.deleteRecursively()
        }
    }

    @Test
    fun deleteModelUnloadsAndRemovesFile() = runBlocking {
        val dir = createTempDirectory("kylian-model-del").toFile()
        try {
            val unloaded = mutableListOf<ParakeetModel>()
            val target = File(dir, ParakeetModel.ULTRA.fileName)
            target.writeBytes(byteArrayOf(1, 2, 3))
            val manager = ModelManager(
                modelsDir = dir,
                scope = this,
                ioDispatcher = Dispatchers.IO,
                onBeforeDelete = { unloaded += it },
            )
            manager.deleteModel(ParakeetModel.ULTRA)
            repeat(50) {
                if (!target.exists() && unloaded.size == 1) return@repeat
                delay(20)
            }
            assertFalse(target.exists())
            assertEquals(listOf(ParakeetModel.ULTRA), unloaded)
            assertTrue(manager.installedIds.value.isEmpty())
        } finally {
            dir.deleteRecursively()
        }
    }
}
