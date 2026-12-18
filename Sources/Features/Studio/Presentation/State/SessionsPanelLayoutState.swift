import Foundation

enum SessionsDetailMode: String, CaseIterable, Sendable {
  case preview
  case map

  var title: String {
    switch self {
    case .preview:
      return "Handoff"
    case .map:
      return "Map"
    }
  }

  var systemImage: String {
    switch self {
    case .preview:
      return "doc.text.magnifyingglass"
    case .map:
      return "point.3.connected.trianglepath.dotted"
    }
  }

  var accessibilityHint: String {
    switch self {
    case .preview:
      return "Shows the handoff context for the selected session."
    case .map:
      return "Shows the selected session's dependencies and resolution issues."
    }
  }
}

enum SessionsPanelLayoutState {
  static func resolvedDetailMode(
    persistedRawValue: String?
  ) -> SessionsDetailMode {
    guard
      let persistedRawValue,
      let mode = SessionsDetailMode(rawValue: persistedRawValue)
    else {
      return .preview
    }

    return mode
  }

  static func persistedRawValue(
    for mode: SessionsDetailMode
  ) -> String {
    mode.rawValue
  }

  /// The selection after a reload: rows that are gone drop out and the rest stay selected. An empty selection
  /// selects the first session. A selection that empties here stays empty, so a vanished session doesn't move
  /// the selection to another one.
  static func reconciledSelection(
    currentSelectedSessionIDs: Set<String>,
    availableSessionIDs: [String]
  ) -> Set<String> {
    guard !currentSelectedSessionIDs.isEmpty else {
      return SessionsSelectionState.selection(focusing: availableSessionIDs.first)
    }

    return currentSelectedSessionIDs.intersection(availableSessionIDs)
  }

  static func workstreamMetadataLine(
    workstreamID: String,
    phase: String
  ) -> String {
    "Workstream \(workstreamID) · Phase \(phase)"
  }

  /// The inspector's map status. The map loads only in Map mode, so Handoff mode points there.
  static func inspectorMapStatusText(
    detailMode: SessionsDetailMode,
    isLoading: Bool,
    mapIsFullyResolved: Bool?,
    unresolvedIssueCount: Int?,
    loadFailed: Bool
  ) -> String {
    if isLoading || mapIsFullyResolved != nil {
      return mapHealthText(
        isLoading: isLoading,
        mapIsFullyResolved: mapIsFullyResolved,
        unresolvedIssueCount: unresolvedIssueCount
      )
    }

    if loadFailed {
      return "Couldn't load"
    }

    if detailMode == .preview {
      return "Open Map to check (⌘2)"
    }

    return mapHealthText(isLoading: false, mapIsFullyResolved: nil, unresolvedIssueCount: nil)
  }

  static func mapHealthText(
    isLoading: Bool,
    mapIsFullyResolved: Bool?,
    unresolvedIssueCount: Int?
  ) -> String {
    if isLoading {
      return "Refreshing…"
    }

    guard let mapIsFullyResolved else {
      return "Unavailable"
    }

    if mapIsFullyResolved {
      return "Resolved"
    }

    return unresolvedIssueSummary(
      issueCount: unresolvedIssueCount ?? 0
    )
  }

  static func unresolvedIssueSummary(
    issueCount: Int
  ) -> String {
    "\(issueCount) issue\(issueCount == 1 ? "" : "s")"
  }
}
