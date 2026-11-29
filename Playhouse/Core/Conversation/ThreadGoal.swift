import Foundation

/// A goal a task's agent keeps pursuing until it is met: a Codex thread goal, which the
/// app-server runs turns for on its own, or Claude Code's `/goal` session hook (see
/// `ClaudeGoal`). `threadID` is the Codex thread or the Claude session that holds it, and
/// `status` is `active`, `paused` or `complete`.
package struct ThreadGoal: Codable, Equatable {
    package let threadID: String
    package let objective: String
    package let status: String
    package let tokenBudget: Int?
    package let tokensUsed: Int?
    package let timeUsedSeconds: Double?

    package enum CodingKeys: String, CodingKey {
        case threadID = "threadId", objective, status, tokenBudget, tokensUsed, timeUsedSeconds
    }

    package init(threadID: String, objective: String, status: String, tokenBudget: Int?, tokensUsed: Int?, timeUsedSeconds: Double?) {
        self.threadID = threadID
        self.objective = objective
        self.status = status
        self.tokenBudget = tokenBudget
        self.tokensUsed = tokensUsed
        self.timeUsedSeconds = timeUsedSeconds
    }
}
