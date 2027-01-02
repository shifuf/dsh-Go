package io.github.ccch1mneyyy.dsh_app.phone

import java.util.concurrent.TimeUnit

internal object RootApkInstall {
    private const val PM = "/system/bin/pm"
    private const val CLEANUP_TIMEOUT_MS = 2_000L
    private val sessionCreated = Regex("""Success: created install session \[(\d+)]""")

    fun run(
        path: String,
        options: List<String>,
        timeoutMs: Long,
        execute: (command: String, timeoutMs: Long) -> RootShell.Result,
    ): RootShell.Result {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        fun step(command: String): RootShell.Result {
            if (Thread.currentThread().isInterrupted) return failure("安装已取消。", "cancelled")
            val remaining = TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime())
            if (remaining <= 0) return failure("安装超时（$timeoutMs ms）。", "timeout")
            return execute(command, remaining)
        }

        val length = step("/system/bin/stat -L -c %s '$path'")
        if (length.error) return length.at("读取 APK 长度")
        val size = length.text.trim().toLongOrNull()?.takeIf { it > 0 }
            ?: return failure("无法确定 APK 长度，或 APK 文件为空。\n${length.text}", "installInvalidSize")
        val installArgs = options + listOf("-S", size.toString())
        val create = step((listOf(PM, "install-create") + installArgs).joinToString(" "))
        val session = create.text.lineSequence().mapNotNull { sessionCreated.matchEntire(it.trim()) }
            .singleOrNull()?.groupValues?.get(1)
        if (session == null) {
            return if (create.error) create.at("创建安装会话")
            else failure("未取得安装会话编号。\n${create.text}", "installUnconfirmed")
        }
        if (create.error) return abandon(session, create.at("创建安装会话"), execute)

        // A pipe (unlike shell redirection) keeps the shared-storage file descriptor out of system_server.
        val write = step("/system/bin/cat '$path' | $PM install-write -S $size $session base.apk -")
        if (write.error) return abandon(session, write.at("写入 APK"), execute)
        if (write.text.trim() != "Success: streamed $size bytes" && write.text.trim() != "Success") {
            return abandon(session, failure("未确认 APK 完整写入。\n${write.text}", "installUnconfirmed"), execute)
        }

        val commit = step("$PM install-commit $session")
        if (commit.error) return abandon(session, commit.at("提交安装"), execute)
        if (confirmed(commit.text)) return commit.copy(text = "Success")
        return abandon(session, failure("安装结果未确认，请先核对。\n${commit.text}", "installUnconfirmed"), execute)
    }

    private fun abandon(
        session: String,
        original: RootShell.Result,
        execute: (String, Long) -> RootShell.Result,
    ): RootShell.Result {
        // Cleanup is part of the original request, even when stopping it interrupted the worker.
        val interrupted = Thread.interrupted()
        val cleanup = try { execute("$PM install-abandon $session", CLEANUP_TIMEOUT_MS) }
        finally { if (interrupted) Thread.currentThread().interrupt() }
        return if (!cleanup.error && confirmed(cleanup.text)) original
        else original.copy(text = "${original.text}\n未能确认安装会话 $session 已清理。\n${cleanup.text}")
    }

    private fun RootShell.Result.at(stage: String) = copy(text = "$stage：\n$text")

    private fun failure(text: String, reason: String) =
        RootShell.Result(text, error = true, summary = PhoneToolCatalog.INSTALL_APK, decision = reason)

    internal fun confirmed(text: String): Boolean {
        val lines = text.lineSequence().map { it.trim() }.filter { it.isNotEmpty() }.toList()
        return lines.lastOrNull() == "Success" && lines.count { it == "Success" } == 1
    }
}
