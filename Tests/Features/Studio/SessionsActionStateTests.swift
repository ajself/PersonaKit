import ContextWorkspaceCore
import Foundation
import Testing

@testable import StudioFeatures

struct SessionsActionStateTests {
  @Test
  func noSelectionDisablesSelectionAndDeleteActions() {
    let state = SessionsActionState(
      selectedSessions: [],
      isLoadingSessionDraft: false
    )

    #expect(state.canCreate)
    #expect(!state.canEdit)
    #expect(!state.canReveal)
    #expect(!state.canRemove)
    #expect(!state.isLoadingDraft)
  }

  @Test
  func projectSelectionEnablesEditRevealAndDelete() {
    let state = SessionsActionState(
      selectedSessions: [makeSession(scope: .project)],
      isLoadingSessionDraft: false
    )

    #expect(state.canCreate)
    #expect(state.canEdit)
    #expect(state.canReveal)
    #expect(state.canRemove)
    #expect(!state.isLoadingDraft)
  }

  @Test
  func globalSelectionDisablesDelete() {
    let state = SessionsActionState(
      selectedSessions: [makeSession(scope: .global)],
      isLoadingSessionDraft: false
    )

    #expect(state.canCreate)
    #expect(state.canEdit)
    #expect(state.canReveal)
    #expect(!state.canRemove)
  }

  @Test
  func loadingDraftDisablesEditAndDeleteButKeepsReveal() {
    let state = SessionsActionState(
      selectedSessions: [makeSession(scope: .project)],
      isLoadingSessionDraft: true
    )

    #expect(state.canCreate)
    #expect(!state.canEdit)
    #expect(state.canReveal)
    #expect(!state.canRemove)
    #expect(state.isLoadingDraft)
  }

  @Test
  func severalProjectSessionsEnableRemoveButNotEditOrReveal() {
    let state = SessionsActionState(
      selectedSessions: [makeSession(id: "session-a", scope: .project), makeSession(id: "session-b", scope: .project)],
      isLoadingSessionDraft: false
    )

    #expect(state.canRemove)
    #expect(state.removeHelp == nil)
    #expect(state.removeTitle == "Remove 2 Sessions…")
    #expect(!state.canEdit)
    #expect(!state.canReveal)
  }

  @Test
  func aMixedSelectionDisablesRemoveAndSaysWhy() {
    let state = SessionsActionState(
      selectedSessions: [makeSession(id: "session-a", scope: .project), makeSession(id: "session-b", scope: .global)],
      isLoadingSessionDraft: false
    )

    #expect(!state.canRemove)
    #expect(state.removeHelp == "Global sessions can't be removed yet.")
    #expect(state.removeTitle == "Remove 2 Sessions…")
  }

  @Test
  func anAllGlobalSelectionDisablesRemoveAndSaysWhy() {
    let state = SessionsActionState(
      selectedSessions: [makeSession(id: "session-a", scope: .global), makeSession(id: "session-b", scope: .global)],
      isLoadingSessionDraft: false
    )

    #expect(!state.canRemove)
    #expect(state.removeHelp == "Global sessions can't be removed yet.")
  }

  @Test
  func anEmptySelectionDisablesRemoveWithoutHelp() {
    let state = SessionsActionState(selectedSessions: [], isLoadingSessionDraft: false)

    #expect(!state.canRemove)
    #expect(state.removeHelp == nil)
    #expect(state.removeTitle == "Remove Session…")
  }

  @Test
  func loadingADraftDisablesRemoveForSeveralSessions() {
    let state = SessionsActionState(
      selectedSessions: [makeSession(id: "session-a", scope: .project), makeSession(id: "session-b", scope: .project)],
      isLoadingSessionDraft: true
    )

    #expect(!state.canRemove)
    #expect(state.removeHelp == nil)
  }

  private func makeSession(
    id: String = "session-a",
    scope: WorkspaceSourceScope
  ) -> WorkspaceSessionListItem {
    WorkspaceSessionListItem(
      id: id,
      personaId: "persona-a",
      directiveId: "directive-a",
      fileURL: URL(fileURLWithPath: "/Workspace/.personakit/Sessions/\(id).session.json"),
      sourceScope: scope
    )
  }
}
