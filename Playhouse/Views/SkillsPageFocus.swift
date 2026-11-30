import PlayhouseCore

/// What a Skills page opened from the composer's `/` menu shows first: a skill's
/// editor, an MCP server's editor, or an MCP server's sign-in with one agent.
package enum SkillsPageFocus: Equatable {
    case skill(id: String)
    case mcpServer(id: String)
    case mcpSignIn(name: String, provider: ConversationProvider)
}
