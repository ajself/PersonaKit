import Testing

@testable import StudioFeatures

struct SessionsPanelLayoutStateTests {
  @Test
  func resolvedDetailModeDefaultsToPreviewWhenRawValueIsMissing() {
    let mode = SessionsPanelLayoutState.resolvedDetailMode(
      persistedRawValue: nil
    )

    #expect(mode == .preview)
  }

  @Test
  func resolvedDetailModeDefaultsToPreviewWhenRawValueIsInvalid() {
    let mode = SessionsPanelLayoutState.resolvedDetailMode(
      persistedRawValue: "invalid"
    )

    #expect(mode == .preview)
  }

  @Test
  func resolvedDetailModeRestoresPersistedRawValue() {
    let mode = SessionsPanelLayoutState.resolvedDetailMode(
      persistedRawValue: SessionsDetailMode.map.rawValue
    )

    #expect(mode == .map)
  }

  @Test
  func persistedRawValueMatchesDetailModeRawValue() {
    let persistedRawValue = SessionsPanelLayoutState.persistedRawValue(
      for: .map
    )

    #expect(persistedRawValue == SessionsDetailMode.map.rawValue)
  }

  @Test
  func reconciledSelectionPreservesExistingSessionWhenStillAvailable() {
    let reconciledSelection = SessionsPanelLayoutState.reconciledSelection(
      currentSelectedSessionIDs: ["session-a"],
      availableSessionIDs: ["session-a", "session-b"]
    )

    #expect(reconciledSelection == ["session-a"])
  }

  @Test
  func reconciledSelectionClearsSelectionWhenSessionNoLongerExists() {
    let reconciledSelection = SessionsPanelLayoutState.reconciledSelection(
      currentSelectedSessionIDs: ["session-a"],
      availableSessionIDs: ["session-b", "session-c"]
    )

    #expect(reconciledSelection.isEmpty)
  }

  @Test
  func reconciledSelectionSelectsFirstAvailableSessionWhenNothingIsSelected() {
    let reconciledSelection = SessionsPanelLayoutState.reconciledSelection(
      currentSelectedSessionIDs: [],
      availableSessionIDs: ["session-a"]
    )

    #expect(reconciledSelection == ["session-a"])
  }

  @Test
  func reconciledSelectionRemainsNilWhenNothingIsAvailable() {
    let reconciledSelection = SessionsPanelLayoutState.reconciledSelection(
      currentSelectedSessionIDs: [],
      availableSessionIDs: []
    )

    #expect(reconciledSelection.isEmpty)
  }

  @Test
  func reconciledSelectionKeepsASurvivingMultiSelectionWhole() {
    let reconciledSelection = SessionsPanelLayoutState.reconciledSelection(
      currentSelectedSessionIDs: ["session-a", "session-c"],
      availableSessionIDs: ["session-a", "session-b", "session-c"]
    )

    #expect(reconciledSelection == ["session-a", "session-c"])
  }

  @Test
  func reconciledSelectionDropsGoneIdsFromAMultiSelection() {
    let reconciledSelection = SessionsPanelLayoutState.reconciledSelection(
      currentSelectedSessionIDs: ["session-a", "session-b", "session-c"],
      availableSessionIDs: ["session-a", "session-c"]
    )

    #expect(reconciledSelection == ["session-a", "session-c"])
  }

  @Test
  func workstreamMetadataLineFormatsWorkstreamSummary() {
    let metadataLine = SessionsPanelLayoutState.workstreamMetadataLine(
      workstreamID: "worktree-squad-lifecycle",
      phase: "planning"
    )

    #expect(metadataLine == "Workstream worktree-squad-lifecycle · Phase planning")
  }

  @Test
  func inspectorMapStatusPointsAtMapModeOnlyFromHandoff() {
    func status(_ mode: SessionsDetailMode) -> String {
      SessionsPanelLayoutState.inspectorMapStatusText(
        detailMode: mode,
        isLoading: false,
        mapIsFullyResolved: nil,
        unresolvedIssueCount: nil,
        loadFailed: false
      )
    }

    #expect(status(.preview) == "Open Map to check (⌘2)")
    #expect(status(.map) == "Unavailable")
  }

  @Test
  func inspectorMapStatusReportsAFailedLoadInMapMode() {
    let statusText = SessionsPanelLayoutState.inspectorMapStatusText(
      detailMode: .map,
      isLoading: false,
      mapIsFullyResolved: nil,
      unresolvedIssueCount: nil,
      loadFailed: true
    )

    #expect(statusText == "Couldn't load")
  }

  @Test
  func inspectorMapStatusShowsLoadingAndLoadedHealth() {
    let loading = SessionsPanelLayoutState.inspectorMapStatusText(
      detailMode: .map,
      isLoading: true,
      mapIsFullyResolved: nil,
      unresolvedIssueCount: nil,
      loadFailed: false
    )
    let unresolved = SessionsPanelLayoutState.inspectorMapStatusText(
      detailMode: .map,
      isLoading: false,
      mapIsFullyResolved: false,
      unresolvedIssueCount: 2,
      loadFailed: false
    )

    #expect(loading == "Refreshing…")
    #expect(unresolved == SessionsPanelLayoutState.unresolvedIssueSummary(issueCount: 2))
  }

  @Test
  func mapHealthTextReturnsRefreshingWhileLoading() {
    let healthText = SessionsPanelLayoutState.mapHealthText(
      isLoading: true,
      mapIsFullyResolved: nil,
      unresolvedIssueCount: nil
    )

    #expect(healthText == "Refreshing…")
  }

  @Test
  func mapHealthTextReturnsUnavailableWhenMapIsMissing() {
    let healthText = SessionsPanelLayoutState.mapHealthText(
      isLoading: false,
      mapIsFullyResolved: nil,
      unresolvedIssueCount: nil
    )

    #expect(healthText == "Unavailable")
  }

  @Test
  func mapHealthTextReturnsResolvedWhenMapIsFullyResolved() {
    let healthText = SessionsPanelLayoutState.mapHealthText(
      isLoading: false,
      mapIsFullyResolved: true,
      unresolvedIssueCount: 0
    )

    #expect(healthText == "Resolved")
  }

  @Test
  func mapHealthTextReturnsIssueCountWhenMapHasResolutionErrors() {
    let healthText = SessionsPanelLayoutState.mapHealthText(
      isLoading: false,
      mapIsFullyResolved: false,
      unresolvedIssueCount: 3
    )

    #expect(healthText == "3 issues")
  }

  @Test
  func mapHealthTextReturnsSingularIssueWhenMapHasSingleResolutionError() {
    let healthText = SessionsPanelLayoutState.mapHealthText(
      isLoading: false,
      mapIsFullyResolved: false,
      unresolvedIssueCount: 1
    )

    #expect(healthText == "1 issue")
  }
}
