/**
 * Where a transcript's turn token counter opens Token Stats (TokenStatsTarget): the window that
 * shows the Token Stats modal registers its opener; the counter (turnTokenUsageRow) calls it with
 * the conversation (a task or the standalone chat) and the turn it closes. With no opener the
 * counter still shows its line and tooltip.
 */
export type TokenStatsTarget = { id: string; turnID?: string }

let opener: ((target: TokenStatsTarget) => void) | undefined

/** Registers the window's Token Stats opener; the returned function unregisters it. */
export function setTokenStatsOpener(open: (target: TokenStatsTarget) => void): () => void {
  opener = open
  return () => { if (opener === open) opener = undefined }
}

export function openTokenStats(target: TokenStatsTarget) {
  opener?.(target)
}
