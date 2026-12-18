import ContextCore
import ContextWorkspaceCore

/// The Sessions list's selection: a set of rows, with one focused session when exactly one row is selected.
///
/// The focused session drives the preview, the map, and navigation. Several selected rows have no focus.
enum SessionsSelectionState {
  /// The only selected row, or nil when none or several are selected.
  static func focusedSessionID(in selection: Set<String>) -> String? {
    selection.count == 1 ? selection.first : nil
  }

  /// The selection that focuses `sessionID`: exactly that row, or no rows for nil.
  static func selection(focusing sessionID: String?) -> Set<String> {
    sessionID.map { [$0] } ?? []
  }

  /// The loaded sessions among `ids`, in `sessions` order. Ids that aren't loaded are dropped.
  ///
  /// A row's context menu passes its own target set here: the whole selection when the clicked row is part of
  /// it, the clicked row alone otherwise.
  static func sessions(
    _ ids: Set<String>,
    in sessions: [WorkspaceSessionListItem]
  ) -> [WorkspaceSessionListItem] {
    sessions.filter { ids.contains($0.id) }
  }

  /// `selection` without the sessions a removal took away.
  static func selection(
    _ selection: Set<String>,
    afterRemoving removed: [ReferenceNode]
  ) -> Set<String> {
    selection.subtracting(removed.lazy.filter { $0.type == .session }.map(\.id))
  }
}
