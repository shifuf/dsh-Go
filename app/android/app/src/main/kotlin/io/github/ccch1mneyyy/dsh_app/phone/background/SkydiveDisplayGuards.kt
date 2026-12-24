package io.github.ccch1mneyyy.dsh_app.phone.background

/** Small pure checks shared by the privileged Skydive display path and its unit tests. */
internal fun hasSkydiveFocusIsolation(flags: Int, resolve: (String) -> Int): Boolean =
    BackgroundDisplayPurpose.TARGET_SELF_CHECK.hasFocusIsolation(flags, resolve)

internal data class SkydiveHandoffTask(
    val taskId: Int,
    val userId: Int,
    val packageName: String,
    val token: Any,
    val childTaskIds: IntArray,
    val childTaskUserIds: IntArray,
    val visible: Boolean = true,
    val focused: Boolean = true,
)

internal data class SkydiveMainFocus(val displayId: Int, val taskId: Int)

internal fun skydiveHandoffRoot(task: SkydiveHandoffTask): OwnedTaskHandoff.Root? {
    if (!OwnedTaskHandoff.isSingleLeaf(task.taskId, task.userId, task.childTaskIds, task.childTaskUserIds)) {
        return null
    }
    return OwnedTaskHandoff.Root(task.taskId, task.userId, task.packageName, task.token)
}

internal fun confirmsSkydiveHandoff(
    source: SkydiveHandoffTask,
    main: SkydiveHandoffTask,
    focus: SkydiveMainFocus,
): Boolean =
    source.taskId == main.taskId &&
        source.userId == main.userId &&
        source.packageName == main.packageName &&
        source.token == main.token &&
        OwnedTaskHandoff.isSingleLeaf(main.taskId, main.userId, main.childTaskIds, main.childTaskUserIds) &&
        main.visible && main.focused &&
        focus.displayId == 0 && focus.taskId == source.taskId
