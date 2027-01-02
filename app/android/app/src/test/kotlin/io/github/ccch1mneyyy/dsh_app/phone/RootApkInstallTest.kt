package io.github.ccch1mneyyy.dsh_app.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RootApkInstallTest {
    private val path = "/sdcard/YunFanLocal/云帆 本地.apk"

    @Test fun installStreamsAnExactLengthAndCommitsThePackageManagerSession() {
        val commands = mutableListOf<String>()
        val result = RootApkInstall.run(path, listOf("-r"), 10_000) { command, _ ->
            commands += command
            when (commands.size) {
                1 -> RootShell.Result("1234", summary = "stat")
                2 -> RootShell.Result("Success: created install session [81]", summary = "create")
                3 -> RootShell.Result("Success: streamed 1234 bytes", summary = "write")
                else -> RootShell.Result("Success", summary = "commit")
            }
        }
        assertFalse(result.error)
        assertEquals("Success", result.text)
        assertEquals(listOf(
            "/system/bin/stat -L -c %s '$path'",
            "/system/bin/pm install-create -r -S 1234",
            "/system/bin/cat '$path' | /system/bin/pm install-write -S 1234 81 base.apk -",
            "/system/bin/pm install-commit 81",
        ), commands)
    }

    @Test fun writeFailureAbandonsTheCreatedSessionAndPreservesTheFailure() {
        val commands = mutableListOf<String>()
        val result = RootApkInstall.run(path, listOf("-r"), 10_000) { command, _ ->
            commands += command
            when (commands.size) {
                1 -> RootShell.Result("456", summary = "stat")
                2 -> RootShell.Result("Success: created install session [82]", summary = "create")
                3 -> RootShell.Result("INSTALL_FAILED", error = true, summary = "write", decision = "failed")
                else -> RootShell.Result("Success", summary = "abandon")
            }
        }
        assertTrue(result.error)
        assertEquals("failed", result.decision)
        assertTrue(result.text.contains("写入 APK"))
        assertTrue(commands.last().endsWith("install-abandon 82"))
    }

    @Test fun failedSessionCleanupIsReportedAlongsideTheOriginalInstallFailure() {
        val commands = mutableListOf<String>()
        val result = RootApkInstall.run(path, listOf("-r"), 10_000) { command, _ ->
            commands += command
            when (commands.size) {
                1 -> RootShell.Result("456", summary = "stat")
                2 -> RootShell.Result("Success: created install session [83]", summary = "create")
                3 -> RootShell.Result("INSTALL_FAILED", error = true, summary = "write", decision = "failed")
                else -> RootShell.Result("daemon stopped", error = true, summary = "abandon", decision = "startFailed")
            }
        }
        assertTrue(result.error)
        assertTrue(result.text.contains("INSTALL_FAILED"))
        assertTrue(result.text.contains("未能确认安装会话 83 已清理"))
        assertTrue(result.text.contains("daemon stopped"))
        assertTrue(commands.last().endsWith("install-abandon 83"))
    }

    @Test fun partialWriteCannotReachCommitEvenWithZeroExitStatus() {
        val commands = mutableListOf<String>()
        val result = RootApkInstall.run(path, listOf("-r", "-t", "--user", "0"), 10_000) { command, _ ->
            commands += command
            when (commands.size) {
                1 -> RootShell.Result("1234", summary = "stat")
                2 -> RootShell.Result("Success: created install session [84]", summary = "create")
                3 -> RootShell.Result("Success: streamed 123 bytes", summary = "write")
                else -> RootShell.Result("Success", summary = "abandon")
            }
        }
        assertEquals("installUnconfirmed", result.decision)
        assertEquals("/system/bin/pm install-create -r -t --user 0 -S 1234", commands[1])
        assertFalse(commands.any { it.contains("install-commit") })
        assertTrue(commands.last().endsWith("install-abandon 84"))
    }

    @Test fun cancellationStillAbandonsTheSessionBeforeRestoringInterruptStatus() {
        val commands = mutableListOf<String>()
        try {
            val result = RootApkInstall.run(path, listOf("-r"), 10_000) { command, _ ->
                commands += command
                when (commands.size) {
                    1 -> RootShell.Result("456", summary = "stat")
                    2 -> {
                        Thread.currentThread().interrupt()
                        RootShell.Result("Success: created install session [85]", summary = "create")
                    }
                    else -> {
                        assertFalse(Thread.currentThread().isInterrupted)
                        RootShell.Result("Success", summary = "abandon")
                    }
                }
            }
            assertEquals("cancelled", result.decision)
            assertTrue(Thread.currentThread().isInterrupted)
            assertEquals(3, commands.size)
            assertEquals("/system/bin/pm install-abandon 85", commands.last())
        } finally {
            Thread.interrupted()
        }
    }

    @Test fun emptyApkIsRejectedBeforeCreatingAPackageManagerSession() {
        val commands = mutableListOf<String>()
        val result = RootApkInstall.run(path, listOf("-r"), 10_000) { command, _ ->
            commands += command
            RootShell.Result("0", summary = "stat")
        }
        assertTrue(result.error)
        assertEquals("installInvalidSize", result.decision)
        assertEquals(1, commands.size)
    }

    @Test fun installIsConfirmedOnlyByOneFinalSuccessLine() {
        assertTrue(RootApkInstall.confirmed("Performing streamed install\nSuccess\n"))
        assertFalse(RootApkInstall.confirmed("Success\nFailure [INSTALL_FAILED]"))
        assertFalse(RootApkInstall.confirmed("Success\nSuccess"))
    }
}
