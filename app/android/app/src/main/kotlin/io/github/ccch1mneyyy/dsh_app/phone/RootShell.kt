package io.github.ccch1mneyyy.dsh_app.phone

import java.io.File
import java.util.concurrent.TimeUnit

internal object RootShell {
    private const val MAX_SHELL_CHARS = 4_000
    private const val MAX_OUTPUT = 8_000
    private const val MAX_FILE_BYTES = 1_000_000

    private data class ApkInstall(val path: String, val options: List<String>)

    fun isLocalApkInstall(args: Args): Boolean = localApkInstall(args) != null

    private fun localApkInstall(args: Args): ApkInstall? {
        if (!args.onlyKeys("command", "timeoutMs") || !validTimeout(args)) return null
        val command = args.strictText("command") ?: return null
        if (command.length > MAX_SHELL_CHARS) return null
        val words = literalArguments(command) ?: return null
        if (words.size < 3 || words[0] !in setOf("pm", "/system/bin/pm") || words[1] != "install") return null
        val path = localApkInstallPath(words.last()) ?: return null
        val options = mutableListOf<String>()
        var index = 2
        while (index < words.lastIndex) {
            when (val option = words[index++]) {
                "-r", "-t", "-d", "-g" -> options += option
                "--user" -> {
                    val user = words.getOrNull(index++)?.takeIf { it.matches(Regex("(?:[0-9]+|all|current)")) } ?: return null
                    options += listOf(option, user)
                }
                else -> return null
            }
        }
        return ApkInstall(path, options)
    }

    fun installApk(env: PhoneEnv, args: Args, execute: (String, String, Long) -> Result): Result {
        val apk = structuredInstall(args) ?: return Result(
            "请提供手机存储中的完整绝对 APK 路径和可选的整数超时。",
            error = true, summary = PhoneToolCatalog.INSTALL_APK, decision = "refused:arguments",
        )
        return installFile(env, apk, args.strictInt("timeoutMs"), execute)
    }

    private fun installFile(env: PhoneEnv, apk: ApkInstall, requestedTimeoutMs: Int?, execute: (String, String, Long) -> Result): Result {
        if (env.shellMode() != ShellMode.FULL) return Result(
            "安装 APK 需要「高危模式」及 su 授权。", error = true, summary = PhoneToolCatalog.INSTALL_APK, decision = "refused:mode",
        )
        val timeoutMs = requestedTimeoutMs?.toLong() ?: 20_000L
        return RootApkInstall.run(apk.path, apk.options, timeoutMs) { command, remainingMs ->
            execute(PhoneToolCatalog.INSTALL_APK, command, remainingMs)
        }
    }

    internal fun localApkInstallPath(path: String?): String? =
        path?.takeIf {
            it.length <= MAX_SHELL_CHARS && it.startsWith("/") && it.endsWith(".apk", ignoreCase = true) &&
                it.none { char -> char == '\\' || char == '\'' || char == '\"' || char == '`' ||
                    char == '$' || char in ";&|<>*?[]{}#" || char.isISOControl() }
        }

    fun isInstallApkArgs(args: Args): Boolean = structuredInstall(args) != null

    private fun structuredInstall(args: Args): ApkInstall? =
        if (args.onlyKeys("path", "timeoutMs") && validTimeout(args))
            localApkInstallPath(args.strictText("path"))
                ?.let { ApkInstall(it, listOf("-r")) } else null

    private fun validTimeout(args: Args): Boolean = !args.provided("timeoutMs") ||
        args.strictInt("timeoutMs")?.let { it in 1_000..120_000 } == true

    // DND may allow installation, so shell operators and expansions must stay outside this exception.
    private fun literalArguments(command: String): List<String>? {
        val words = mutableListOf<String>()
        var word: StringBuilder? = null
        var quote: Char? = null
        for (char in command) {
            when {
                char.isISOControl() && char != '\t' -> return null
                quote != null -> {
                    if (char == quote) quote = null
                    else {
                        if (quote == '"' && char in "\\${'$'}`") return null
                        checkNotNull(word).append(char)
                    }
                }
                char == ' ' || char == '\t' -> {
                    word?.let { words += it.toString() }
                    word = null
                }
                else -> {
                    if (word == null) word = StringBuilder()
                    when (char) {
                        '\'', '"' -> quote = char
                        in "\\${'$'}`;&|<>()*?[]{}#" -> return null
                        else -> word.append(char)
                    }
                }
            }
        }
        if (quote != null) return null
        word?.let { words += it.toString() }
        return words
    }

    data class Result(val text: String, val error: Boolean = false, val summary: String, val decision: String? = null)

    fun run(env: PhoneEnv, args: Args, execute: (String, String, Long) -> Result): Result {
        val localInstall = localApkInstall(args)
        if (localInstall != null) return installFile(env, localInstall, args.strictInt("timeoutMs"), execute)
        return run(env, args.str("command").orEmpty(), args.int("timeoutMs"), execute)
    }

    private fun run(env: PhoneEnv, command: String, requestedTimeoutMs: Int?, execute: (String, String, Long) -> Result): Result {
        val mode = env.shellMode()
        if (mode == ShellMode.ORIGINAL) {
            return Result(
                "这个档位没有开启终端能力。请用户在 设置 → 终端权限 里切到「进阶模式」或「高危模式」。",
                error = true,
                summary = PhoneToolCatalog.SHELL,
                decision = "refused:original",
            )
        }
        val shellSummary = command.take(120).replace('\n', ' ')
        if (command.isEmpty()) {
            return Result("command 不能为空。", error = true, summary = shellSummary)
        }
        if (command.length > MAX_SHELL_CHARS) {
            return Result(
                "命令太长（上限 $MAX_SHELL_CHARS 字符）。",
                error = true,
                summary = shellSummary,
            )
        }
        when (val v = ShellGuard.judge(mode, command, env.allowedCommands(), env.sdcardAllowed())) {
            is ShellVerdict.Deny -> return Result(
                v.reason,
                error = true,
                summary = shellSummary,
                decision = "refused:guard",
            )
            is ShellVerdict.Confirm -> return Result(
                "这条命令要执行脚本（${v.script ?: command}），需要用户在弹窗里确认。把命令内容告诉用户，等他点确认再重试。",
                error = true,
                summary = shellSummary,
                decision = "needs-confirm",
            )
            ShellVerdict.Allow -> Unit
        }

        val timeoutMs = (requestedTimeoutMs?.toLong() ?: 20_000L).coerceIn(1_000L, 120_000L)
        return execute(shellSummary, command, timeoutMs)
    }

    fun execute(env: PhoneEnv, summary: String, command: String, timeoutMs: Long): Result {
        val outDir = checkNotNull(env.cacheDir())
        val outFile = File(outDir, ".dsh_shell_${System.nanoTime()}.out")
        val proc = try {
            ProcessBuilder("su", "-c", command)
                .redirectErrorStream(true)
                .redirectOutput(outFile)
                .redirectInput(ProcessBuilder.Redirect.from(File("/dev/null")))
                .start()
        } catch (e: Exception) {
            outFile.delete()
            return Result(
                "跑不起来：${e.javaClass.simpleName}${e.message?.let { "：$it" } ?: ""}。这台手机可能没有 root。",
                error = true,
                summary = summary, decision = "startFailed",
            )
        }
        var cancelled = false
        val finished = try {
            proc.waitFor(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            cancelled = true
            false
        }
        if (!finished) killTree(proc)
        if (cancelled) Thread.currentThread().interrupt()

        val raw = try {
            if (!outFile.exists()) {
                ""
            } else if (outFile.length() > MAX_FILE_BYTES) {
                val head = ByteArray(MAX_FILE_BYTES)
                val n = outFile.inputStream().use { it.read(head) }
                String(head, 0, maxOf(n, 0), Charsets.UTF_8) + "\n…（只保留前 $MAX_FILE_BYTES 字节）"
            } else {
                outFile.readText()
            }
        } catch (_: java.io.IOException) {
            return Result("无法读取命令输出。", error = true, summary = summary, decision = "readFailed")
        } finally {
            outFile.delete()
        }

        val body = if (raw.length > MAX_OUTPUT) {
            raw.take(MAX_OUTPUT) + "\n…（截断到 $MAX_OUTPUT 字符）"
        } else {
            raw
        }
        if (cancelled) return Result("（已取消）\n$body", error = true, summary = summary, decision = "cancelled")
        return commandResult(summary, body, if (finished) proc.exitValue() else null, timeoutMs)
    }

    internal fun commandResult(summary: String, body: String, exitCode: Int?, timeoutMs: Long): Result =
        when (exitCode) {
            null -> Result("（超时 ${timeoutMs}ms，已终止）\n$body", error = true, summary = summary, decision = "timeout")
            0 -> Result(body.ifBlank { "（没有输出）" }, summary = summary)
            else -> Result("（退出码 $exitCode）\n$body", error = true, summary = summary, decision = "failed")
        }

    /** 先杀子再杀父：destroyForcibly 杀不掉 su 拉起来的子进程。 */
    private fun killTree(p: Process) {
        val pid = pidOf(p)
        if (pid == null) {
            p.destroyForcibly()
            return
        }
        runCatching {
            val children = HashMap<Long, MutableList<Long>>()
            File("/proc").listFiles()?.forEach { d ->
                val c = d.name.toLongOrNull() ?: return@forEach
                val stat = runCatching { File(d, "stat").readText() }.getOrNull() ?: return@forEach
                val parts = stat.substringAfterLast(')').trim().split(' ')
                val ppid = parts.getOrNull(1)?.toLongOrNull() ?: return@forEach
                children.getOrPut(ppid) { mutableListOf() }.add(c)
            }
            val order = ArrayList<Long>()
            val queue = ArrayDeque<Long>()
            queue.add(pid)
            var depth = 0
            while (queue.isNotEmpty() && depth < 16) {
                repeat(queue.size) {
                    val cur = queue.removeFirst()
                    order.add(cur)
                    children[cur]?.let { queue.addAll(it) }
                }
                depth++
            }
            order.asReversed().forEach { signal(it) }
        }.onFailure { p.destroyForcibly() }
    }

    private fun pidOf(p: Process): Long? =
        Regex("""pid=(\d+)""").find(p.toString())?.groupValues?.get(1)?.toLongOrNull()

    private fun signal(pid: Long) {
        val sent = runCatching {
            val m = Class.forName("android.os.Process")
                .getMethod("sendSignal", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType)
            m.invoke(null, pid.toInt(), 9)
            true
        }.getOrDefault(false)
        if (!sent) {
            runCatching {
                ProcessBuilder("kill", "-9", pid.toString()).start().waitFor(1, TimeUnit.SECONDS)
            }
        }
    }
}
