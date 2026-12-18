import ContextWorkspaceCore

/// Package-scoped action state for Sessions list and detail controls.
struct SessionsActionState {
  static let globalRemovalHelp = "Global sessions can't be removed yet."

  let canCreate: Bool
  let canEdit: Bool
  let canReveal: Bool
  let canRemove: Bool
  /// Why Remove is disabled, when the reason is worth showing.
  let removeHelp: String?
  let removeTitle: String
  let isLoadingDraft: Bool

  /// Edit and Reveal act on one session; Remove acts on all of `selectedSessions`.
  init(
    selectedSessions: [WorkspaceSessionListItem],
    isLoadingSessionDraft: Bool
  ) {
    let hasSingleSelection = selectedSessions.count == 1
    let hasGlobalSession = selectedSessions.contains { $0.sourceScope != .project }
    canCreate = true
    canEdit = hasSingleSelection && !isLoadingSessionDraft
    canReveal = hasSingleSelection
    canRemove = !selectedSessions.isEmpty && !hasGlobalSession && !isLoadingSessionDraft
    removeHelp = hasGlobalSession ? Self.globalRemovalHelp : nil
    removeTitle = Self.removeTitle(count: selectedSessions.count)
    isLoadingDraft = isLoadingSessionDraft
  }

  static func removeTitle(count: Int) -> String {
    count > 1 ? "Remove \(count) Sessions…" : "Remove Session…"
  }
}
