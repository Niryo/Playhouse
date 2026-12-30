package enum PlayhouseEventName {
    package static let taskCreated = "task.created"
    package static let taskUpdated = "task.updated"
    package static let taskDeleted = "task.deleted"
    package static let taskStatusChanged = "task.statusChanged"
    package static let taskDone = "task.done"
    package static let pullRequestMerged = "task.pullRequestMerged"
    package static let appFocus = "app.focus"
    package static let appLaunched = "app.launched"
    package static let pluginStateChanged = "plugin.stateChanged"
    package static let agentFinished = "agent.finished"

    package static let names = [
        taskCreated, taskUpdated, taskDeleted, taskStatusChanged, taskDone, pullRequestMerged,
        appFocus, appLaunched, pluginStateChanged, agentFinished
    ]
}
