import ContextCore
import ContextWorkspaceCore
import SwiftUI

/// Sessions list panel with CRUD actions, multi-select removal, and project/global scope labels.
struct SessionsListTabView: View {
  let items: [WorkspaceSessionListItem]
  let snapshot: WorkspaceSnapshot
  @Binding var searchText: String
  @Binding var selectedSessionIDs: Set<String>
  let sessionActionErrorMessage: String?
  /// The state of the selected sessions.
  let actionState: SessionsActionState
  let onNewSession: () -> Void
  let onRemoveSessions: ([WorkspaceSessionListItem]) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      StudioActionBarView(
        actions: actionItems,
        isLoading: actionState.isLoadingDraft,
        searchText: $searchText,
        searchPrompt: "Search Sessions"
      )

      if let sessionActionErrorMessage {
        Text(sessionActionErrorMessage)
          .font(.footnote)
          .foregroundStyle(.red)
          .padding(.horizontal, 12)
          .padding(.top, 8)
      }

      List(items, id: \.id, selection: $selectedSessionIDs) { session in
        StudioListRow(
          title: session.id,
          subtitle: SessionsListRowState.subtitle(for: session, in: snapshot),
          scope: session.sourceScope
        )
      }
      .contextMenu(forSelectionType: String.self) { ids in
        // SwiftUI passes the whole selection for a selected row and only the clicked row otherwise.
        if !ids.isEmpty {
          removeButton(for: SessionsSelectionState.sessions(ids, in: snapshot.sessions))
        }
      }
      .focusedValue(\.studioSessionRemoval, removalCommand)
      .overlay {
        if items.isEmpty {
          emptyState
        }
      }
      .padding(.top, sessionActionErrorMessage == nil ? 0 : 8)
    }
  }

  private var removalCommand: StudioSessionRemovalCommand {
    let sessions = SessionsSelectionState.sessions(selectedSessionIDs, in: snapshot.sessions)
    return StudioSessionRemovalCommand(
      title: actionState.removeTitle,
      isEnabled: actionState.canRemove,
      perform: { onRemoveSessions(sessions) }
    )
  }

  private func removeButton(for sessions: [WorkspaceSessionListItem]) -> some View {
    let state = SessionsActionState(
      selectedSessions: sessions,
      isLoadingSessionDraft: actionState.isLoadingDraft
    )
    return Button(state.removeTitle, systemImage: "trash") {
      onRemoveSessions(sessions)
    }
    .disabled(!state.canRemove)
    .help(state.removeHelp ?? "")
  }

  private var actionItems: [StudioActionItem] {
    [
      StudioActionItem(
        id: "new-session",
        group: .primary,
        title: "New",
        systemImage: "plus",
        role: .primary,
        isEnabled: actionState.canCreate,
        action: onNewSession
      )
    ]
  }

  @ViewBuilder
  private var emptyState: some View {
    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      ContentUnavailableView(
        "No Sessions",
        systemImage: "clock.arrow.circlepath",
        description: Text("A session pairs a persona with a directive. Create one to resolve its contract.")
      )
    } else {
      ContentUnavailableView.search(text: searchText)
    }
  }
}
