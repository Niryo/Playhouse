import Foundation

/// Who a Playhouse CLI command is for. `playhouse help --for <audience>` lists only that
/// agent's commands, and each agent's instructions point it there instead of listing commands.
/// The CLI, the daemon and the app each compile this file.
package enum CLIAudience: String, CaseIterable {
    /// The standalone chat, which manages the board for the user.
    case chat
    /// A read-only side chat beside a task's conversation. `SideChatReadOnlyPolicy` lets it
    /// run exactly these commands, so this audience is also its permission list.
    case sideChat = "side-chat"
    /// A task's own agent.
    case task
    /// The agent of the standalone plugin editor.
    case pluginEditor = "plugin-editor"
}

/// One CLI command: what the parser accepts and what `help` shows for it.
package struct CLICommand {
    /// The command words, such as `task create`. A word may list alternatives that share the
    /// rest of the declaration, as in `schedule clear|pause|resume|run-now`.
    package let path: String
    /// Everything after the command words.
    package let arguments: String
    /// One line on what the command does.
    package let summary: String
    /// The agents whose help lists it. Empty for an internal command, which the app, the
    /// daemon or the scheduler runs: help lists it for people and marks it internal.
    package let audiences: Set<CLIAudience>

    /// Each word's alternatives.
    package var words: [[String]] { path.split(separator: " ").map { $0.split(separator: "|").map(String.init) } }
    package var group: String { words[0][0] }
    package var usage: String { arguments.isEmpty ? path : "\(path) \(arguments)" }
    package var isInternal: Bool { audiences.isEmpty }

    /// Every command the path spells out: `schedule clear`, `schedule pause`, and so on.
    package var expandedPaths: [String] {
        words.reduce([""]) { paths, alternatives in
            paths.flatMap { path in alternatives.map { path.isEmpty ? $0 : "\(path) \($0)" } }
        }
    }

    /// Whether `args` start with this command's words.
    package func matches(_ args: [String]) -> Bool { matchesPrefix(args, length: words.count) }

    /// Whether the first `length` words of `args` match this command's first words.
    package func matchesPrefix(_ args: [String], length: Int) -> Bool {
        guard length <= words.count, args.count >= length else { return false }
        return zip(words.prefix(length), args.prefix(length)).allSatisfy { $0.contains($1) }
    }

    package init(path: String, arguments: String, summary: String, audiences: Set<CLIAudience>) {
        self.path = path
        self.arguments = arguments
        self.summary = summary
        self.audiences = audiences
    }
}

/// The Playhouse CLI's commands, declared once. The CLI accepts only a command declared here
/// and `help` prints these declarations, so a command can't exist without its help entry.
/// Agent instructions describe behavior and send agents to `help --for <audience>` for
/// capabilities, so a new command reaches the agents in its audiences with no other change.
package enum CLICommandCatalog {
    /// The name help and usage messages use for the CLI.
    package static let name = "playhouse"

    private static let all = Set(CLIAudience.allCases)
    /// The board as an agent that manages it sees it: the standalone chat and a task's agent.
    private static let board: Set<CLIAudience> = [.chat, .task]
    /// The read-only board commands a side chat can also run.
    private static let readBoard: Set<CLIAudience> = [.chat, .sideChat, .task]
    private static let chat: Set<CLIAudience> = [.chat]
    private static let task: Set<CLIAudience> = [.task]
    private static let plugin: Set<CLIAudience> = [.pluginEditor, .task]
    private static let internalUse: Set<CLIAudience> = []

    private static func command(_ path: String, _ arguments: String, _ summary: String, _ audiences: Set<CLIAudience>) -> CLICommand {
        CLICommand(path: path, arguments: arguments, summary: summary, audiences: audiences)
    }

    package static let commands: [CLICommand] = [
        command("help", "[<group> ...] [--for <\(CLIAudience.allCases.map(\.rawValue).joined(separator: "|"))>]",
                "Show these commands; name a group (also `<group> --help`) or an audience to narrow the list.", all),
        command("status", "", "Show that the bridge daemon answers, with its version and process ID.", board),
        command("version", "", "Show the installed Playhouse version, build and release channel.", all),

        command("board list", "", "List every task on the board.", board),
        command("task list", "[--status <status>] [--active] [--limit <n> [--offset <n>]]",
                "List tasks with their IDs, titles, statuses and repositories, newest first; --active leaves Done out.", readBoard),
        command("task get|show", "<task-id>", "Show one task: status, description, repositories, worktrees, pull requests and schedule.", readBoard),
        command("task create", "--title <title> --prompt <text> [--root <path>...] [--provider <codex|claude|opencode>]",
                "Create a task in Backlog with its full description; --root adds a context folder. Creating a task does not start it.", readBoard),
        command("task create", "--title <title> --prompt <text> --repo <path> [--repo <path>...] [--branch <repo-path>=<name>] [--branch-from <repo-path>=<ref>] [--merge-target <repo-path>=<local-branch>] [--provider <codex|claude|opencode>] [--pr-mode <manual|pr|green|merge>]",
                "Create a task that works in repositories, each checked out into its own worktree; --pr-mode presets its pull request mode (see task pr mode).", readBoard),
        command("task new", "[--provider <codex|claude|opencode>]",
                "Create the empty Untitled task New Task opens; task delete --if-empty discards it while it is still empty.", internalUse),
        command("task import-conversation", "--file <path>", "Import a Claude session or Codex rollout (macOS).", internalUse),
        command("task rename", "<task-id> --title <title>", "Rename a task.", readBoard),
        command("task prompt", "<task-id> --text <prompt>", "Replace a task's saved description without starting it.", readBoard),
        command("task prompt", "<task-id> --text <prompt> --status \"In Progress\" --submitted true", "Save a task's description and start the task with it.", board),
        command("task start", "<task-id>", "Start a Backlog task now with its saved description, as the Send button on its board card does.", board),
        command("task move", "<task-id> <Backlog|In Progress|Blocked|Waiting Response|Review|Done> [--allow-unmerged]",
                "Move a task to another column. Done archives it and removes its worktrees; --allow-unmerged closes open linked pull requests before archiving.", board),
        command("task move", "<task-id> Done --discard-changes", "Move a task to Done although its worktrees have uncommitted changes, discarding them.", task),
        command("task move", "<task-id> Done --skip-merge-check",
                "Move a task to Done on the merges already shown for its pull requests, as the merged checkmark on its card does, without asking GitHub again.", internalUse),
        command("task dependency list", "<task-id>", "Show the tasks a task depends on and the tasks that depend on it, each with its status.", board),
        command("task dependency add", "<task-id> --on <task-id> [--on <task-id>...]",
                "Make a task wait for other tasks: a Backlog task starts once each dependency has merged all its linked pull requests, or is Done.", board),
        command("task dependency remove", "<task-id> --on <task-id> [--on <task-id>...]", "Stop a task waiting for other tasks.", board),
        command("task dependency choices", "<task-id> [--search <text>]",
                "List the tasks a task could wait for, by title or ID, as the Add dependencies dialog does.", internalUse),
        command("task dependency start-ready", "", "Start every Backlog task whose dependencies are satisfied.", internalUse),
        command("task delete", "<task-id> [--if-empty]", "Delete a task or discard it only if it is an empty pending task.", chat),
        command("task delete-check", "<task-id>", "Report whether deleting a task needs the user's confirmation.", internalUse),
        command("task token-usage", "<task-id> [--turn <turn-id>]", "Show a task's token usage by turn and tool; --turn shows only that turn.", board),
        command("task token-waste", "<task-id> [--turn <turn-id>]", "Show where a task's tokens went on repeated or cache-missed input; --turn reads only that turn's requests.", board),
        command("task cpu-usage", "<task-id>", "Show the CPU time a task's agents used.", board),
        command("task raw-input", "<task-id> [--turn <turn-id>] [--agent <id>] [--scope final|all|request] [--request <n>] [--order transcript|size|rent] [--query <text>] [--offset <n>] [--limit <n>] [--focus <item>]",
                "List the raw input items a task sent its provider.", internalUse),
        command("task raw-input-export", "<task-id> [--turn <turn-id>] [--agent <id>] [--request <n>] [--format text|json]", "Export a task's raw provider input.", internalUse),
        command("task raw-input-text", "<task-id> --item <n> [--turn <turn-id>] [--agent <id>] [--offset <n>] [--length <n>]", "Read one raw provider input item's text.", internalUse),
        command("task draft", "<task-id> --text <draft> [--image <path>...] [--if-draft-revision <revision>] [--write-revision <revision>]", "Save the composer draft: its text and every attached image.", internalUse),
        command("task draft-title", "<task-id>", "Name an untitled task from its saved draft, as Back from the composer does.", internalUse),
        command("task comments", "<task-id> --json <comments-array> [--append]",
                "Save unsent review comments with the draft; [] clears them and --append adds only new ones.", internalUse),
        command("task comments", "<task-id> edit <comment-id> --text <text>", "Change an unsent comment; empty text deletes it.", internalUse),
        command("task comments", "<task-id> list", "List the unsent comments saved with the draft.", internalUse),
        command("task roots get|set", "<task-id> [--root <path>...]", "Read or replace a task's context folders.", internalUse),
        command("task terminal", "<task-id>", "Open a terminal in the task's workspace.", internalUse),
        command("task changes list", "<task-id>", "List the task's changed files and whether each was viewed.", internalUse),
        command("task changes diff", "<task-id> --repository <path> --path <relative-path> --group <unviewed|viewed>", "Show one changed file's diff.", internalUse),
        command("task changes mark-viewed|mark-unviewed", "<task-id> --repository <path> --path <relative-path>", "Mark one changed file viewed or unviewed.", internalUse),
        command("task changes mark-all-viewed", "<task-id>", "Mark every changed file viewed.", internalUse),
        command("task title", "<task-id> --prompt <text>", "Generate a task title from a prompt.", internalUse),
        command("task reconcile", "<task-id>", "Reconcile a task's stored turn state with its provider.", internalUse),

        command("epic list", "[--all]", "List the Backlog's epics with their tasks and progress; --all includes epics marked done.", board),
        command("epic get|show", "<epic-id>", "Show one epic: its tasks, their statuses, and how many are waiting, in progress and done.", board),
        command("epic create", "--title <title> [--task <task-id>...]", "Create an epic in the Backlog, optionally grouping tasks into it.", board),
        command("epic rename", "<epic-id> --title <title>", "Rename an epic.", board),
        command("epic add", "<epic-id> --task <task-id> [--task <task-id>...]", "Add tasks to an epic, taking each out of any other epic.", board),
        command("epic remove", "<epic-id> --task <task-id> [--task <task-id>...]", "Take tasks out of an epic; they stay on the board as ordinary tasks.", board),
        command("epic expand|collapse", "<epic-id>", "Open or close an epic on the Backlog.", board),
        command("epic done", "<epic-id>", "Mark an epic done once all its tasks are done, which takes it off the Backlog.", board),
        command("epic reopen", "<epic-id>", "Return an epic marked done to the Backlog.", board),
        command("epic delete", "<epic-id> [--delete-tasks]", "Delete an epic and ungroup its tasks. With --delete-tasks, delete its Backlog tasks too.", chat),

        command("label list", "", "List the board's labels by name, each with its color and the tasks it tags.", board),
        command("label get|show", "<label-id>", "Show one label: its name, its color and the tasks it tags.", board),
        command("label create", "--name <name> [--task <task-id>...]", "Create a label in its own color, optionally tagging tasks with it.", board),
        command("label rename", "<label-id> --name <name>", "Rename a label on every task it tags.", board),
        command("label add", "<label-id> --task <task-id> [--task <task-id>...]", "Tag tasks with a label, shown on their cards beside their epic.", board),
        command("label remove", "<label-id> --task <task-id> [--task <task-id>...]", "Take a label off tasks; off its last task, the label is deleted.", board),
        command("label delete", "<label-id>", "Delete a label, taking it off every task; the tasks stay.", board),

        command("task progress publish", "<task-id> --type <planning|searching|building|running|testing|reviewing|writing|committing> [--detail <text>]",
                "Show what the task's agent is doing on its card.", task),
        command("task progress custom", "<task-id> --label <label> [--detail <text>]", "Show a custom progress label on the task's card.", task),
        command("task progress clear", "<task-id>", "Clear the task's progress report.", task),
        command("task todo add", "<task-id> --title <text> [--title <text>...]",
                "Add todos, checkpoints of the task's work shown beside its conversation; each gets a short number.", task),
        command("task todo start", "<task-id> <todo-id>", "Mark a todo in progress; its circle spins until it is completed, cancelled or unset.", task),
        command("task todo complete", "<task-id> <todo-id>", "Mark a todo done.", task),
        command("task todo cancel", "<task-id> <todo-id>", "Cross out a todo that is no longer needed.", task),
        command("task todo unset", "<task-id> <todo-id>", "Make a todo pending again; a completed or cancelled one moves to the bottom of the list.", task),
        command("task todo list", "<task-id>", "List the task's todos with their numbers and status.", task),
        command("task outcome", "<task-id> <completed|waiting-response|blocked> [--reason <text>]",
                "Report how the turn ended: completed moves the task to Review, blocked (which needs --reason) to Blocked.", task),

        command("task repository add", "<task-id> --repo <path>", "Add a repository to a task, creating its worktree.", task),
        command("task repository add-batch|replace", "<task-id> --repo <path> [--repo <path>...]", "Add several repositories, or replace the task's repositories.", task),
        command("task repository add-worktree", "<task-id> --repo <path> [--branch <name>] [--branch-from <ref>]",
                "Add another worktree, on its own new branch, of a repository the task already has.", task),
        command("task repository add-worktree", "<task-id> --repo <path> --existing-branch <name>",
                "Add a worktree that checks out a branch origin already has (such as an open pull request's head), so pushes update it; no new branch is made.", task),
        command("task repository edit", "<task-id> (--repo <path>|--worktree <path>) --branch <name> --branch-from <ref> [--merge-target <ref>]",
                "Change a worktree's branch, base and merge target before it starts.", task),
        command("task repository resolve", "<task-id> (--repo <path>|--worktree <path>) [--worktree-branch <branch>]",
                "Work out a worktree's default branch-from and merge target before it starts, when they are still empty.", task),
        command("task repository remove", "<task-id> (--repo <path>|--worktree <path>) [--worktree-branch <branch>] [--all-worktrees]",
                "Remove a repository's worktree from the task; with several worktrees of one repository, pass --worktree, or --repo with --all-worktrees to remove them all.", task),
        command("task repository renew", "<task-id> (--repo <path>|--worktree <path>) [--worktree-branch <branch>]",
                "After a worktree's pull request merged, start a fresh worktree from the latest merge target.", task),
        command("task repository recent", "<task-id>", "List repositories recently used with tasks.", internalUse),
        command("task repository select", "<task-id> --repo <path> [--repo <path>...]",
                "Select repositories as the Add repository picker does: pending until the next turn, and remembered for the next new task.", internalUse),

        command("task pr create", "<task-id> [--if-needed] [--title <title>] [--body <text>]", "Open pull requests for the task's worktrees.", task),
        command("task pr link", "<task-id> (--worktree <path>|--repo <path>) --url <pr-url>",
                "Register a pull request opened outside Playhouse; its head must be the worktree's branch.", task),
        command("task pr link", "<task-id> --url <pr-url>",
                "Link any GitHub pull request by URL alone, with no worktree (for example one opened in a repository the task never cloned). The card shows its state and checks; it moves onto a worktree of its repository and head branch once the task has one, and autopilot checks it out when it must change it.", task),
        command("task pr unlink", "<task-id> --url <pr-url>", "Remove a pull request linked by URL alone from the task.", task),
        command("task pr status", "<task-id> [--review-threads] [--shared]", "Show the task's pull requests, their checks and, with --review-threads, review threads.", board),
        command("task pr sync|conflicts", "<task-id>", "Refresh, or check for conflicts the task's pull requests.", board),
        command("task pr resolve", "<task-id> <resolve-and-push|resolve-only|keep>", "Act on the task's pull request conflicts.", internalUse),
        command("task pr mode", "<task-id>", "Show the task's pull request mode: manual, pr, green or merge.", board),
        command("task pr mode", "<task-id> set <manual|pr|green|merge>",
                "Choose the task's pull request mode, as its card's pill does; a Backlog task keeps it until it reaches Review, where pr opens its pull request, green also keeps it green, and merge also merges it.", board),
        command("task pr autopilot", "<task-id> [--merge] [--reset-attempts] [--confirm-with <plugin-id>]",
                "Run one pass of pull request autopilot: keep the task's pull requests green, and merge them with --merge.", task),

        command("monitor list", "", "List monitors with their next run and unread notifications.", board),
        command("monitor models", "--provider <claude|codex|opencode> [--directory <path>]", "List models for a prompt action. Without a directory, refresh the provider cache.", board),
        command("monitor get", "<monitor-id>", "Show a monitor and its configuration.", board),
        command("monitor create", "--config <json-file|->", "Create a monitor from JSON with optional model and effort for prompt actions.", board),
        command("monitor edit", "<monitor-id> --config <json-file|->", "Replace a monitor's JSON configuration, including prompt model and effort.", board),
        command("monitor enable|disable", "<monitor-id>", "Enable a monitor or disable it and cancel its current poll.", board),
        command("monitor remove", "<monitor-id>", "Permanently remove a monitor and its notification history.", board),
        command("monitor run-now", "<monitor-id>", "Start an enabled monitor poll immediately.", board),
        command("monitor history", "<monitor-id>", "Read a monitor's notifications, newest first.", board),
        command("monitor mark-read", "<monitor-id> --through <notification-id>", "Mark a monitor's notifications as read through the given ID.", board),
        command("monitor control", "<monitor-id> <stop|disable|delete>", "Set the current monitor action's disposition on success.", board),
        command("monitor notify", "<monitor-id> --message <text>", "Publish a notification for a monitor.", board),

        command("diagnostics record", "--event <ui.interaction.started|composer.draft> [--field <name>=<value>]... [--action <uuid>]",
                "Record a window's interaction or composer event in the diagnostics log, under an action ID.", internalUse),
        command("schedule list", "", "List scheduled tasks and when each runs next.", board),
        command("schedule set", "<task-id> --prompt <text> --once <ISO8601> [--title <title>] [--image <path>...] [--mode default|plan] [--model <id>]",
                "Schedule a task to start once with this prompt, at a time such as 2026-11-20T09:00:00+02:00. Create the task first.", board),
        command("schedule set", "<task-id> --prompt <text> --repeat <hourly|daily|weekdays|weekly> --title <title> [--time HH:MM] [--minute MM] [--weekday mon] [--image <path>...] [--mode default|plan] [--model <id>]",
                "Start a task with this prompt on a repeating schedule, at local time; a repeating task needs a title.", board),
        command("schedule set", "<task-id> (--once <ISO8601> | --repeat <hourly|daily|weekdays|weekly> [--time HH:MM] [--minute MM] [--weekday mon])",
                "Without --prompt, move a scheduled task's next run and keep its saved prompt.", board),
        command("schedule clear|pause|resume|run-now", "<task-id>", "Remove, pause, resume, or immediately run a task's schedule.", board),
        command("schedule tick", "[--now <ISO8601>]", "Start every scheduled task that is due; the scheduler runs this each minute.", internalUse),
        command("schedule agent", "", "Show the background scheduler login item's status and whether macOS waits for the user to allow it.", internalUse),

        command("chat open", "", "Open the standalone chat in the app.", internalUse),
        command("chat status", "", "Show the standalone chat's turn state.", internalUse),
        command("chat page list", "[--limit <n>] [--title <text>]", "List the chat's pages, newest first.", chat),
        command("chat page search", "<query>", "Search the chat's pages.", chat),
        command("chat page read", "<page-id>", "Load one page's messages.", chat),
        command("chat page turns", "", "Show which page each of the chat's turns was filed on.", internalUse),
        command("chat page new", "--title <title>", "Start a new page; close-turn starts one itself when the topic changes.", internalUse),
        command("chat page close-turn", "<chat-id> --continues <true|false> [--new-title <title>] [--summary-hint <text>]",
                "File this turn under the current page, or under a new titled page.", chat),
        command("chat bubble send", "--message <text> [--context-page <id>]... [--image <path>]...",
                "Ask on a new page that runs alongside the chat, in a bubble the chat takes back when it closes.", internalUse),
        command("chat bubble list", "", "List the chat's open parallel pages.", internalUse),
        command("chat bubble close", "<bubble-id>", "Close a finished parallel page, inserting it into the chat at its placeholder.", internalUse),

        command("workspace repos list", "", "List the repositories under the repository suggestions folder.", readBoard),
        command("workspace suggest", "--parent <path>", "Suggest repository folders under a parent folder.", internalUse),

        command("plugin mode", "[--on|--off]", "Show or set Add Plugin mode, in which the user picks where a new plugin's button goes.", chat),
        command("plugin list", "", "List installed plugins.", [.chat, .task, .pluginEditor]),
        command("plugin enable|disable|delete", "--id <plugin-id>", "Enable, disable, or delete an installed plugin.", chat),
        command("plugin state", "--id <plugin-id> [--key <key> --value <json>]", "Read a plugin's saved state, or set one key (null removes it).", plugin),
        command("plugin event", "<task.statusChanged|task.done|task.pullRequestMerged|app.focus|plugin.stateChanged|app.launched|agent.finished|plugin.timer> [--payload <json>]", "Send an app event to plugins.", plugin),
        command("plugin render", "(--file <plugin.js> | --page <catalog-page> | --plugin <plugin-id> [--task <task-id>]) [--props <json>] [--event <testID>:<event>[:<value>] | @<app-event>[:<json>] | +<seconds>...] [--advance <seconds>] [--mock <command>[:<tool>]=<json>...]",
                "Render a plugin without the app and report its node tree and errors.", plugin),
        command("plugin service", "(--file <index.js> | --plugin <plugin-id>) --event <name>[:<json payload>]... [--props <json>] [--mock <command>[:<tool>]=<json>...]",
                "Run a plugin's background handlers for events and report their bridge calls, state writes and errors.", plugin),
        command("plugin services", "", "List the plugins with a background half and the events each hears.", internalUse),
        command("mcp call", "--tool <mcp__server__tool> [--arguments <json>] [--plugin <plugin-id>] [--provider <claude|codex|opencode>] [--timeout <seconds>]",
                "Call an MCP tool directly through Claude Code or Codex, with no model turn.", plugin),
        command("shell run", "--command <bash command> [--arg <value>...] [--cwd <path>] [--env NAME=value...] [--stdin <text>] [--timeout <seconds>] [--plugin <plugin-id>]",
                "Run a bash command as a plugin's Playhouse.shell.run does and report its output and exit code.", plugin),
        command("agent run", "--plugin <plugin-id> --prompt <text> [--provider <claude|codex|opencode>] [--model <model-id>] [--allowed-tool <tool>...] [--json-schema <json>] [--context <json>] [--cwd <path>]",
                "Start a plugin's background agent; its service hears agent.finished.", plugin),
        command("agent cancel", "--plugin <plugin-id> --run <run-id>", "Stop a plugin's background agent.", plugin),
        command("agent runs", "[--plugin <plugin-id>]", "List plugins' background agents that are still running.", plugin),
        command("plugin refresh|sessions", "", "Reload plugins from disk, or list open plugin editor sessions.", internalUse),
        command("plugin edit|save|discard|versions", "--id <plugin-id>", "Open, save, discard, or list versions of a plugin's editor draft.", internalUse),
        command("plugin restore", "--id <plugin-id> --version <n>", "Restore a saved plugin version into its draft.", internalUse),
        command("plugin author", "--placement <mainSidebar|conversationSidebar|conversationToolbar|composerActions|taskItem> [--provider <codex|claude|opencode>] [--name <name> --presentation <popover|modal|sidebar|page|inline>]",
                "Start authoring a new plugin at a placement.", internalUse),

        command("conversation history", "<task-id> [--limit <messages>] [--before <message-id> | --after <message-id> | --page <chat-page-id>] [--defer-images] [--defer-tool-calls] [--include-task] [--presentation] [--check-submission <text> [--submitted-after <message-id>]]",
                "Read conversation history, optionally including the reconciled task or checking a submission.", board),
        command("conversation outline", "<task-id>",
                "Map a task's conversation by position: each turn's user message, its agent messages and tool calls, and its final answer.", readBoard),
        command("conversation read", "<task-id> [--at <position>[,<position>...]] [--from <position>] [--to <position>] [--kinds <user,steer,agent,final,plan,subagent,playhouse,tool>] [--include-tools]",
                "Read entries of a task's conversation by position: whole numbers are messages, decimals (12.3) are the tool calls after message 12.", readBoard),
        command("conversation send", "<task-id> --message <text> [--image <path>]... [--mode <default|plan>] [--model <model-id>] [--answer <question-id>=<answer>...] [--context-page <page-id>]... [--new-page] [--defer-images] [--submit-draft <text> [--draft-revision <revision>]]",
                "Send a message to a task's agent, starting a turn; prints JSON event lines and then a final response.", chat),
        command("conversation suggestion", "<task-id> [--send | --edit [--replace-draft] | --dismiss | --recover]",
                "Show the next prompt Playhouse suggests after the task's latest turn, send it as the next message, put it in the draft to edit (replacing a typed draft only with --replace-draft), dismiss it, or request recovery of a missing reply.", chat),
        command("conversation queue", "<task-id> --message <text> [--image <path>]...", "Queue a message to send when the task's current turn ends.", chat),
        command("conversation queue-list", "<task-id>", "List a task's queued messages.", chat),
        command("conversation queue-retry|queue-remove|queue-steer", "<task-id> <message-id>", "Retry, remove, or steer with a queued message.", internalUse),
        command("conversation queue-edit", "<task-id> <message-id> --message <text>", "Replace a queued message's text, keeping its place and images.", internalUse),
        command("conversation steer", "<task-id> --message <text> [--image <path>]...", "Add a message to the task's running turn.", chat),
        command("conversation stop", "<task-id> [--confirm-background-work <confirmation-id>]", "Stop the turn, returning a confirmation ID when background work is running.", chat),
        command("conversation models", "<task-id> [--cached [--provider <claude|codex|opencode>]]", "List the models the task's provider offers; --cached reads the last saved list, of another provider with --provider.", chat),
        command("conversation model", "<task-id> [set <model-id>]", "Show or set the task's model.", chat),
        command("conversation effort", "<task-id> [set <low|medium|high|xhigh>]", "Show or set the task's reasoning effort.", chat),
        command("conversation context-mode", "<task-id> [set <full|optimized>]",
                "Show or set whether follow-ups resume the whole conversation (full) or start fresh, seeded sessions (optimized); one setting shared by every board task.", chat),
        command("conversation provider", "<task-id> [set <codex|claude|opencode> [--keep-default]|capabilities]", "Show or set the task's provider (which also becomes the default unless --keep-default), or show what it supports.", chat),
        command("conversation goal", "<task-id> <get|set|pause|resume|clear> [--text <objective>]", "Manage a Codex or Claude task's goal; on Claude, set and resume run the goal's turn and return when it ends.", chat),
        command("conversation artifact begin", "<task-id> --title <text> --format <pdf|html|mp4> [--url <url>]", "Declare a deliverable with an optional HTTP(S) source URL and obtain its staging path.", board),
        command("conversation artifact publish", "<task-id> <artifact-id>", "Publish the staged file as the artifact preview.", board),
        command("conversation artifact list", "<task-id>", "List the conversation’s declared artifacts.", board),
        command("conversation present-image", "<task-id> --image <path> [--caption <text>]", "Show an image in the task's conversation.", task),
        command("conversation tool-calls", "<task-id> --turn <id> --first <id> --last <id> [--timeline-order] [--offset <count>]", "Load a page of calls from a deferred history group.", internalUse),
        command("conversation images", "<task-id> --message <message-id> [--message <message-id>]...", "Load images deferred from history.", internalUse),
        command("conversation runtime|cpu-usage", "[--watch]", "Show which turns are running, or their CPU use.", internalUse),
        command("conversation watch", "<task-id> [--await-held-turn] [--await-next-turn]", "Stream a task's conversation events.", internalUse),
        command("conversation answered-async", "<task-id>", "List asynchronous questions already answered.", internalUse),
        command("conversation answer-async", "<task-id> <item-id> --answer <text> [--answer <text>]... [--mode default|plan]", "Answer an asynchronous question.", internalUse),
        command("conversation answer-user-input", "<task-id> <request-id> --answer <question-id>=<answer> [--answer <question-id>=<answer>]...", "Answer an agent's question.", internalUse),
        command("conversation repair-user-input", "<task-id> --from-task <source-task-id>", "Repair a question's answers from another task.", internalUse),
        command("conversation subagent-history", "<task-id> --activity <activity-json>", "Read a subagent's history.", internalUse),
        command("conversation side-chat", "<task-id> --message <text> (--selection <text> [--source <json>] | --side-chat <side-chat-id>) [--model <model-id>] [--effort <low|medium|high|xhigh>]",
                "Start or continue a side chat about selected text.", internalUse),
        command("conversation side-chats", "<task-id>", "List a task's side chats.", internalUse),
        command("conversation side-chat-close", "<task-id> <side-chat-id>", "Close a side chat's live session.", internalUse),

        command("skills list", "[--task <task-id>] [--include-bundled true]", "List skills: a task's repository skills, global skills and built-ins.", board),
        command("skills get", "--skill <skill-id> [--task <task-id>] [--include-bundled true]", "Read one skill's SKILL.md.", board),
        command("skills create", "--scope <repo|private|global> --name <name> --description <text> [--body <text>] [--field <name>=<value>...] [--task <task-id>] [--root <repo-path>]",
                "Create a skill.", chat),
        command("skills update", "--skill <skill-id> (--content <text>|--content-file <path>|[--description <text>] [--body <text>] [--field <name>=<value>...]) [--task <task-id>]",
                "Change a skill.", chat),
        command("skills move", "--skill <skill-id> --scope <repo|private|global> [--root <repo-path>] [--task <task-id>]", "Move a skill to another scope.", chat),
        command("skills enable|disable|link|unlink", "--skill <skill-id> [--task <task-id>]",
                "Turn a skill on or off in Playhouse sessions, or link it into both providers' layouts or unlink it.", chat),
        command("skills delete", "--skill <skill-id> [--skill <skill-id>...] [--task <task-id>]", "Delete skills.", chat),
        command("skills fix", "--task <task-id> --skill <skill-id> [--skill <skill-id>...]", "Start a task's agent fixing invalid skills.", internalUse),
        command("skills bridge", "--task <task-id> [--message <text>]", "Bridge a task's skills between providers.", internalUse),
        command("rules list", "[--task <task-id>]", "List instruction rules: a task's repository rules and global rules.", board),
        command("rules get", "--rule <rule-id> [--task <task-id>]", "Read one rule.", board),
        command("rules create", "--scope <repo|global> [--name <name>] [--path <glob>...] --body <text> [--task <task-id>] [--root <repo-path>]", "Create a rule.", chat),
        command("rules update", "--rule <rule-id> (--content <text>|--content-file <path>) [--task <task-id>]", "Change a rule.", chat),
        command("rules enable|disable|link|unlink", "--rule <rule-id> [--task <task-id>]", "Turn a rule on or off, or link or unlink it for both providers.", chat),
        command("rules delete", "--rule <rule-id> [--rule <rule-id>...] [--task <task-id>]", "Delete rules.", chat),
        command("rules fix", "--task <task-id> --rule <rule-id> [--rule <rule-id>...]", "Start a task's agent fixing rules.", internalUse),
        command("rules bridge", "--task <task-id>", "Bridge a task's rules between providers.", internalUse),
        command("mcp list", "[--task <task-id>]", "List MCP servers: a task's repository servers and global servers.", board),
        command("mcp get", "--server <server-id> [--task <task-id>]", "Read one MCP server's definition.", board),
        command("mcp status", "[--task <task-id>] [--provider <claude|codex|opencode>] [--progress true]", "Show whether each MCP server connects and is signed in; --progress prints each agent's answer as it arrives.", board),
        command("mcp create", "--scope <repo|global> --name <name> (--command <command> [--arg <arg>...] [--env NAME=value...] | --url <url> [--header \"Name: value\"...] | --config-json <json>) [--task <task-id>] [--root <repo-path>]",
                "Add an MCP server.", chat),
        command("mcp update", "--server <server-id> (--command ... | --url ... | --config-json <json>) [--task <task-id>]", "Change an MCP server.", chat),
        command("mcp enable|disable|link", "--server <server-id> [--task <task-id>]", "Turn an MCP server on or off, or link it for both providers.", chat),
        command("mcp delete", "--server <server-id> [--server <server-id>...] [--task <task-id>]", "Delete MCP servers.", chat),
        command("mcp fix", "--task <task-id> --server <server-id> [--server <server-id>...]", "Start a task's agent fixing MCP servers.", internalUse),
        command("mcp bridge", "--task <task-id>", "Bridge a task's MCP servers between providers.", internalUse),
        command("mcp authenticate|authenticate-wait", "--provider <claude|codex|opencode> --name <server-name> [--task <task-id>]", "Sign in to an MCP server, or wait for that sign-in.", internalUse),
        command("mentions list", "--task <task-id> [--query <text>]", "List what the composer's @-mention menu offers.", internalUse),
        command("slash-commands list", "--task <task-id> [--query <text>] [--complete] [--draft <text>]", "List the composer's slash commands.", internalUse),
        command("slash-commands run", "--task <task-id> --command <name> [--item <item-id> [--button <button-id>]] [--confirm] [--draft <text>]", "Run a composer slash command.", internalUse),

        command("settings get", "", "Show Playhouse's settings, such as the repository suggestions folder and default provider.", board),
        command("settings set-appearance", "<dark|light>", "Set the app's appearance.", chat),
        command("settings set-default-provider", "<codex|claude|opencode>", "Set the provider new tasks and chats use.", chat),
        command("settings set-token-usage-color-max", "<tokens>", "Set the token count that colors a task's usage fully.", chat),
        command("settings set-cpu-usage-color-max", "<percent>", "Set the CPU percentage that colors a task's usage fully.", chat),
        command("settings set-status-sounds", "<on|off>", "Turn status change sounds on or off.", chat),
        command("settings set-prompt-suggestions", "<on|off>", "Turn suggested next prompts after each turn on or off.", chat),
        command("settings set-auto-compaction", "[--enabled <true|false>] [--idle-minutes <minutes>] [--minimum <tokens>]", "Configure automatic context compaction of idle tasks.", chat),
        command("settings prompts", "", "Show the system prompts Playhouse sends on its own, with their defaults and whether each was changed.", board),
        command("settings set-prompt", "<pr-description|green|merge-conflicts|task-title|prompt-suggestion> (--text <text> | --file <path>)", "Change a system prompt's guidance; Playhouse keeps adding the parts its flows need.", chat),
        command("settings reset-prompt", "<pr-description|green|merge-conflicts|task-title|prompt-suggestion>", "Reset a system prompt to its default.", chat),
        command("settings set-parent", "<path>", "Set the folder Playhouse suggests repositories from.", chat),
        command("settings clear-parent", "", "Clear the folder Playhouse suggests repositories from.", internalUse),
        command("settings set-last-repositories", "--repo <path>...", "Remember the repositories the next new task starts with.", internalUse),
        command("providers list", "", "Show whether each AI provider's CLI is installed, and its official install command.", chat),
        command("providers install", "<codex|claude|opencode>", "Install a provider's CLI with its official installer.", internalUse),
        command("usage get", "[--refresh|--watch]", "Show Codex and Claude account usage and limits.", chat),
        command("usage login|switch-account", "<codex|claude|opencode>", "Sign in to a provider, or switch its account.", internalUse),
        command("archive search", "<query> [--scope <all|titles|content>]", "Search Done titles and stored conversations.", internalUse),

        command("update status", "", "Show the app update's state.", chat),
        command("update check", "[--automatic true|--at-launch true]", "Check for an app update.", chat),
        command("update download|cancel|launched|dismiss-notice", "", "Download an update, cancel it, or record a launch or dismissed notice.", internalUse),
        command("update install", "[--when-idle true]", "Install a downloaded update and relaunch.", internalUse),
        command("update start-pending", "", "On Linux, start a queued package install's authorization from the desktop app's session; the Electron window runs this.", internalUse),
        command("update verify-bundle", "--bundle <app> [--replacing <installed app>] [--version <x.y.z>]", "Verify a downloaded app bundle's signature and version (on Linux, an installation's files against its package).", internalUse),
        command("update apply", "--staged <app> --target <app> --state-dir <path> [--service-name <name>] [--socket-path <path>] [--relaunch-env <NAME=value>...]",
                "Install a staged update; the daemon runs this.", internalUse),
        command("daemon info|shutdown", "", "Show the bridge daemon's details, or stop it.", internalUse),
        command("hook side-chat-pre-tool-use", "", "Claude Code's read-only side chat hook, which reads one tool call on standard input.", internalUse),
    ]

    /// The groups in the order help shows them.
    package static var groups: [String] {
        commands.map(\.group).reduce(into: []) { groups, group in if !groups.contains(group) { groups.append(group) } }
    }

    /// The declaration `args` invoke, if any.
    package static func command(matching args: [String]) -> CLICommand? {
        commands.first { $0.matches(args) }
    }

    /// Whether the CLI declares this path or one of its alternatives.
    package static func declares(_ path: String) -> Bool {
        commands.contains { $0.path == path || $0.expandedPaths.contains(path) }
    }

    /// `executable <path>` for a declared command path, such as `task progress clear`. Agent
    /// instructions build their protocol commands with it; a debug build stops on a path the
    /// CLI doesn't declare, and the CLI's unit checks cover every path the instructions use.
    package static func invocation(_ path: String, executable: String) -> String {
        assert(declares(path), "The CLI declares no command \(path).")
        return "\(executable) \(path)"
    }

    /// The commands `help` lists for the leading command `words` and `audience`.
    package static func commands(selecting words: [String], for audience: CLIAudience?) -> [CLICommand] {
        commands.filter { command in
            (words.isEmpty || command.matchesPrefix(words, length: words.count))
                && (audience.map { command.audiences.contains($0) } ?? true)
        }
    }

    /// The help for `help [<words>...] [--for <audience>]`; `executable` is the CLI's path.
    package static func helpText(selecting words: [String], for audience: CLIAudience?, executable: String) -> String {
        let selected = commands(selecting: words, for: audience)
        let scope = words.isEmpty ? "" : " \(words.joined(separator: " "))"
        var lines = [
            "Playhouse CLI\(scope) commands\(audience.map { " for the \($0.rawValue) audience" } ?? ""). `\(name)` stands for this CLI: \(executable)",
            "Run `\(name) help <group>` or `\(name) <group> --help` for one group, and add `--for <\(CLIAudience.allCases.map(\.rawValue).joined(separator: "|"))>` for the commands one agent can use.",
            "Results are JSON. Conversation commands use the task's provider; tasks without one use Codex.",
        ]
        if selected.isEmpty {
            lines.append("")
            lines.append("No\(scope) commands are available\(audience.map { " to the \($0.rawValue) audience" } ?? "").")
        }
        for group in groups {
            let entries = selected.filter { $0.group == group }
            guard !entries.isEmpty else { continue }
            lines.append("")
            lines.append("\(group):")
            for entry in entries {
                lines.append("  \(name) \(entry.usage)")
                lines.append("      \(entry.summary)\(entry.isInternal ? " (internal)" : "")")
            }
        }
        if audience == nil, selected.contains(where: \.isInternal) {
            lines.append("")
            lines.append("Internal commands are run by the Playhouse app, its daemon or its scheduler; agents never need them.")
        }
        return lines.joined(separator: "\n")
    }
}
