import ContextCore
import ContextWorkspaceCore
import Foundation
import Testing

@testable import StudioFeatures

struct SessionsSelectionStateTests {
  // MARK: - Focus

  @Test
  func oneSelectedRowIsTheFocusedSession() {
    #expect(SessionsSelectionState.focusedSessionID(in: ["session-a"]) == "session-a")
  }

  @Test
  func severalSelectedRowsHaveNoFocusedSession() {
    #expect(SessionsSelectionState.focusedSessionID(in: ["session-a", "session-b"]) == nil)
  }

  @Test
  func noSelectedRowsHaveNoFocusedSession() {
    #expect(SessionsSelectionState.focusedSessionID(in: []) == nil)
  }

  @Test
  func focusingASessionSelectsExactlyThatRow() {
    #expect(SessionsSelectionState.selection(focusing: "session-b") == ["session-b"])
    #expect(SessionsSelectionState.selection(focusing: nil).isEmpty)
  }

  // MARK: - Context menu targets

  @Test
  func contextMenuTargetsKeepEverySelectedRowTheMenuIsHanded() {
    // SwiftUI picks the set (every selected id for a selected row); this covers what the menu does with it.
    let targets = SessionsSelectionState.sessions(["session-a", "session-c"], in: sessions)
    let state = SessionsActionState(selectedSessions: targets, isLoadingSessionDraft: false)

    #expect(targets.map(\.id) == ["session-a", "session-c"])
    #expect(state.removeTitle == "Remove 2 Sessions…")
    #expect(state.canRemove)
  }

  @Test
  func contextMenuTargetsForASingleClickedRowReadAsOneSession() {
    // SwiftUI hands an unselected row's menu only that row's id.
    let targets = SessionsSelectionState.sessions(["session-b"], in: sessions)
    let state = SessionsActionState(selectedSessions: targets, isLoadingSessionDraft: false)

    #expect(targets.map(\.id) == ["session-b"])
    #expect(state.removeTitle == "Remove Session…")
    #expect(state.canRemove)
  }

  @Test
  func contextMenuTargetsDropIdsThatArentLoaded() {
    let targets = SessionsSelectionState.sessions(["session-a", "session-gone"], in: sessions)

    #expect(targets.map(\.id) == ["session-a"])
  }

  // MARK: - After a removal

  @Test
  func removedSessionsLeaveTheSelection() {
    let selection = SessionsSelectionState.selection(
      ["session-a", "session-b", "session-c"],
      afterRemoving: [
        ReferenceNode(type: .session, id: "session-a"),
        ReferenceNode(type: .persona, id: "session-b"),
        ReferenceNode(type: .session, id: "session-c"),
      ]
    )

    #expect(selection == ["session-b"])
  }

  @Test
  func removingEverySelectedSessionEmptiesTheSelectionSoTheReloadSelectsTheFirstRow() {
    let selection = SessionsSelectionState.selection(
      ["session-a", "session-b"],
      afterRemoving: [
        ReferenceNode(type: .session, id: "session-a"),
        ReferenceNode(type: .session, id: "session-b"),
      ]
    )

    #expect(selection.isEmpty)
    #expect(
      SessionsPanelLayoutState.reconciledSelection(
        currentSelectedSessionIDs: selection,
        availableSessionIDs: ["session-c"]
      ) == ["session-c"]
    )
  }

  private var sessions: [WorkspaceSessionListItem] {
    ["session-a", "session-b", "session-c"].map { id in
      WorkspaceSessionListItem(
        id: id,
        personaId: "persona-a",
        directiveId: "directive-a",
        fileURL: URL(fileURLWithPath: "/Workspace/.personakit/Sessions/\(id).session.json"),
        sourceScope: .project
      )
    }
  }
}
