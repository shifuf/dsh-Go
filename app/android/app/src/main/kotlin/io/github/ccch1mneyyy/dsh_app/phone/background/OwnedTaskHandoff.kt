package io.github.ccch1mneyyy.dsh_app.phone.background

internal enum class HandoffMoveState(val wire: String) {
    NOT_MOVED("notMoved"), MOVED("moved"), UNCONFIRMED("unconfirmed")
}

/** The display stays owned in every outcome. Only a verified foreground app is named. */
internal data class BackgroundTaskHandoff(val state: HandoffMoveState, val packageName: String? = null,
                                         val reason: String? = null)

/** One user handoff per owner, serialized by the existing privileged core lock. */
internal class OwnedTaskHandoff {
    data class Root(val id: Int, val user: Int, val packageName: String, val token: Any)
    companion object {
        fun isSingleLeaf(task: Int, user: Int, childIds: IntArray?, childUsers: IntArray?): Boolean =
            childIds?.singleOrNull() == task && childUsers?.singleOrNull() == user

        fun shouldRetryConfirmation(state: HandoffMoveState?, packageName: String?): Boolean =
            packageName == null && state != HandoffMoveState.NOT_MOVED
    }

    private var attempted: Root? = null
    private var refused = false

    fun unavailable() = BackgroundTaskHandoff(
        if (attempted == null || refused) HandoffMoveState.NOT_MOVED else HandoffMoveState.UNCONFIRMED)

    fun confirm(task: Root, onMain: (Root) -> BackgroundTaskHandoff?, retry: () -> Boolean): BackgroundTaskHandoff? {
        while (true) {
            val result = runCatching { onMain(task) }.getOrNull()
            if (!shouldRetryConfirmation(result?.state, result?.packageName) || !retry()) return result
        }
    }

    fun transfer(
        current: () -> Root?,
        move: (Root) -> Boolean,
        onMain: (Root) -> BackgroundTaskHandoff?,
        retryConfirmation: () -> Boolean = { false },
    ): BackgroundTaskHandoff {
        var task = attempted
        if (task == null) {
            task = runCatching(current).getOrNull() ?: return unavailable()
            if (runCatching(current).getOrNull() != task) return unavailable()
            attempted = task // Even a lost reply cannot move a second task.
            refused = runCatching { !move(task) }.getOrDefault(false)
            if (refused) return unavailable()
        }
        return confirm(task, onMain, retryConfirmation) ?: unavailable()
    }
}
