import Foundation

/// Claude Code's native goal: `/goal <condition>` adds a session-scoped Stop hook, and after
/// each response a separate check decides whether the condition holds, so the turn keeps
/// working until it does. Claude Code runs the command itself, also in the `-p` stream-json
/// mode Playhouse uses, records it in the session's transcript (`commandRun` on the
/// `local_command` entry, then `goal_status` attachments) and restores an unmet goal when the
/// session resumes; `/goal clear` removes it. Playhouse sends the command as a turn's whole
/// prompt and reads the goal back from that transcript, so Claude Code stays its owner.
///
/// Unlike a Codex goal, which the shared app-server keeps pursuing with no client attached,
/// a Claude goal works only inside a turn. Pausing is Playhouse's own: the goal is cleared
/// in the session, so a follow-up doesn't pursue it, and its objective is kept here until it
/// is resumed (sent again) or cleared.
package enum ClaudeGoal {
    package static let clearCommand = "/goal clear"

    package static func command(objective: String) -> String {
        "/goal \(objective)"
    }

    /// Whether `text` is a `/goal` command, which Claude Code only recognizes at the very
    /// start of the prompt: a bare `/goal`, `/goal clear` or `/goal <condition>`.
    package static func isCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/goal") else { return false }
        return trimmed.dropFirst(5).first.map(\.isWhitespace) ?? true
    }

    /// The condition a `/goal <condition>` prompt sets; nil for any other prompt, for the bare
    /// `/goal` (which reports the goal) and for `/goal clear`.
    package static func objective(inCommand text: String) -> String? {
        guard isCommand(text) else { return nil }
        let objective = text.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(5)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return objective.isEmpty || objective == "clear" ? nil : objective
    }

    /// The session's goal as Claude Code recorded it in its transcript: the last `/goal`
    /// command that set or cleared one, and whether a later check found it met. A goal Claude
    /// Code cleared on its own once it was met reads as `complete` with the check's duration
    /// and tokens; one still unmet reads as `active` with the time worked on it so far.
    package static func read(sessionID: String, configDirectory: String) -> ThreadGoal? {
        guard let file = ClaudeSessionUsageReader.sessionFile(sessionID: sessionID, configDirectory: configDirectory),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        var goal: ThreadGoal?
        var setAt: Date?
        var lastActivityAt: Date?
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            let timestamp = (entry["timestamp"] as? String).flatMap(Self.date)
            if let command = entry["commandRun"] as? [String: Any], command["command"] as? String == "goal" {
                let arguments = (command["args"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if arguments == "clear" {
                    goal = nil
                } else if !arguments.isEmpty {
                    goal = ThreadGoal(threadID: sessionID, objective: arguments, status: "active", tokenBudget: nil, tokensUsed: nil, timeUsedSeconds: 0)
                    setAt = timestamp
                }
                lastActivityAt = timestamp ?? lastActivityAt
                continue
            }
            if let attachment = entry["attachment"] as? [String: Any], attachment["type"] as? String == "goal_status",
               attachment["met"] as? Bool == true, let current = goal, current.status == "active",
               (attachment["condition"] as? String).map({ $0 == current.objective }) ?? true {
                let milliseconds = (attachment["durationMs"] as? NSNumber)?.doubleValue
                goal = ThreadGoal(
                    threadID: sessionID, objective: current.objective, status: "complete", tokenBudget: nil,
                    tokensUsed: (attachment["tokens"] as? NSNumber)?.intValue,
                    timeUsedSeconds: milliseconds.map { $0 / 1000 } ?? Self.seconds(from: setAt, to: timestamp)
                )
                continue
            }
            if goal?.status == "active", let timestamp { lastActivityAt = timestamp }
        }
        guard let goal, goal.status == "active" else { return goal }
        return ThreadGoal(
            threadID: sessionID, objective: goal.objective, status: "active", tokenBudget: nil, tokensUsed: nil,
            timeUsedSeconds: Self.seconds(from: setAt, to: lastActivityAt)
        )
    }

    private static func seconds(from start: Date?, to end: Date?) -> Double {
        guard let start, let end else { return 0 }
        return max(0, end.timeIntervalSince(start))
    }

    private static func date(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

/// The objective of a Claude goal the user paused, which Playhouse keeps while the goal is
/// cleared in the session (see `ClaudeGoal`), with the time it had been pursued.
package enum ClaudeGoalPauseStore {
    package static func objectiveKey(taskID: UUID) -> String {
        "playhouse.claude.goal-paused-objective.\(taskID.uuidString)"
    }

    package static func timeKey(taskID: UUID) -> String {
        "playhouse.claude.goal-paused-time.\(taskID.uuidString)"
    }

    package static func paused(taskID: UUID, sessionID: String, defaults: UserDefaults) -> ThreadGoal? {
        guard let objective = defaults.string(forKey: objectiveKey(taskID: taskID)) else { return nil }
        return ThreadGoal(
            threadID: sessionID, objective: objective, status: "paused", tokenBudget: nil, tokensUsed: nil,
            timeUsedSeconds: defaults.object(forKey: timeKey(taskID: taskID)) as? Double ?? 0
        )
    }

    package static func save(taskID: UUID, goal: ThreadGoal, defaults: UserDefaults) {
        defaults.set(goal.objective, forKey: objectiveKey(taskID: taskID))
        defaults.set(goal.timeUsedSeconds ?? 0, forKey: timeKey(taskID: taskID))
    }

    package static func remove(taskID: UUID, defaults: UserDefaults) {
        defaults.removeObject(forKey: objectiveKey(taskID: taskID))
        defaults.removeObject(forKey: timeKey(taskID: taskID))
    }

    /// A met goal the user cleared. Claude Code already cleared it in the session once it was
    /// met, so its transcript still reads it as complete; Playhouse remembers the clear, as a
    /// Codex thread forgets its cleared goal.
    package static func clearedKey(taskID: UUID) -> String {
        "playhouse.claude.goal-cleared-complete.\(taskID.uuidString)"
    }

    package static func isCleared(_ goal: ThreadGoal, taskID: UUID, defaults: UserDefaults) -> Bool {
        goal.status == "complete" && defaults.string(forKey: clearedKey(taskID: taskID)) == "\(goal.threadID)\n\(goal.objective)"
    }

    package static func saveCleared(_ goal: ThreadGoal, taskID: UUID, defaults: UserDefaults) {
        defaults.set("\(goal.threadID)\n\(goal.objective)", forKey: clearedKey(taskID: taskID))
    }
}
