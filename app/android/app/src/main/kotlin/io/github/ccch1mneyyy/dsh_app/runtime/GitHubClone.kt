package io.github.ccch1mneyyy.dsh_app.runtime

import android.content.Context
import java.io.File
import java.util.Base64
import java.util.concurrent.TimeUnit

internal object GitHubClone {
    private val repository = Regex("[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}")

    // The credential travels over stdin. Git's remote URL, argv and local config stay shareable.
    // Publish from the same filesystem only after a successful checkout. A concurrent winner keeps it.
    internal val script = """
        set -eu
        dest="/root/workspace/github/${'$'}1"
        parent=${'$'}{dest%/*}
        mkdir -p -- "${'$'}parent"
        if [ -e "${'$'}dest" ] || [ -L "${'$'}dest" ]; then exit 17; fi
        stage=${'$'}(mktemp -d "${'$'}parent/.clone-XXXXXXXX")
        trap 'rm -rf -- "${'$'}stage"' EXIT
        IFS= read -r authorization
        export authorization GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
        /usr/bin/git --config-env=http.https://github.com/.extraHeader=authorization \
            -c http.followRedirects=false -c http.lowSpeedLimit=1 -c http.lowSpeedTime=60 \
            clone --quiet -- "https://github.com/${'$'}1.git" "${'$'}stage"
        unset authorization
        mv -nT -- "${'$'}stage" "${'$'}dest"
        if [ -d "${'$'}stage" ]; then exit 17; fi
    """.trimIndent()

    fun run(context: Context, manifest: RuntimeManifest, rootfs: File, repo: String, token: String,
            current: () -> Boolean): String? {
        if (!repository.matches(repo) || repo.substringAfter('/') in setOf(".", "..", ".git") || token.isBlank()) {
            return "github_invalid"
        }
        val tmp = File(context.cacheDir, "proot-tmp").apply { mkdirs() }
        val root = rootfs.canonicalPath
        fun expand(value: String) = value.replace("{NATIVE_LIB_DIR}", context.applicationInfo.nativeLibraryDir)
            .replace("{ROOTFS}", root).replace("{TMP}", tmp.absolutePath)
        val end = manifest.launchArgv.indexOf("{GUEST_ENV}")
        if (end < 0) return "runtime_unavailable"
        val prefix = manifest.launchArgv.take(end).map(::expand)
        val builder = ProcessBuilder(prefix + listOf("/bin/sh", "-c", script, "github-clone", repo))
            .directory(context.filesDir).redirectErrorStream(true).redirectOutput(File("/dev/null"))
        builder.environment().apply {
            clear()
            put("PATH", "/system/bin:/system/xbin")
            put("ANDROID_ROOT", "/system")
            put("ANDROID_DATA", "/data")
            manifest.launchEnv.forEach { (key, value) -> put(key, expand(value)) }
        }
        val child = builder.start()
        try {
            val encoded = Base64.getEncoder().encodeToString("x-access-token:$token".toByteArray())
            child.outputStream.use { it.write("Authorization: Basic $encoded\n".toByteArray()) }
            while (!child.waitFor(1, TimeUnit.SECONDS)) {
                if (!current()) return "runtime_unavailable"
            }
            return when (child.exitValue()) {
                0 -> null
                17 -> "github_exists"
                else -> "github_clone_failed"
            }
        } finally {
            if (child.isAlive) child.destroyForcibly()
        }
    }
}
