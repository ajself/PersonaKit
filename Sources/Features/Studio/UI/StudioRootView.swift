import ContextCore
import ContextWorkspaceCore
import SwiftUI

/// Root Studio split view with sidebar navigation, session editing, and diagnostics.
public struct StudioRootView: View {
  let workspaceStore: WorkspaceStore
  @State private var selection: SidebarItem?
  @State private var selectedLibraryItemID: String?
  /// The Sessions list's selection. The focused session is derived from it.
  @State private var selectedSessionIDs: Set<String> = []
  @State private var searchTextBySidebarItem: [SidebarItem: String] = [:]
  @State private var sidebarVisibility = NavigationSplitViewVisibility.all
  @State private var isAgentSetupPresented = false
  @SceneStorage("studio.inspector.isPresented")
  private var isInspectorPresented = false
  @SceneStorage(StudioInspectorMode.storageKey)
  private var inspectorModeRawValue = StudioInspectorMode.primary.rawValue

  public init(
    workspaceStore: WorkspaceStore,
    initialSection: StudioLaunchSection = .sessions
  ) {
    self.workspaceStore = workspaceStore
    self._selection = State(initialValue: SidebarItem(section: initialSection))
  }

  public var body: some View {
    NavigationSplitView(columnVisibility: $sidebarVisibility) {
      StudioSidebarView(selection: $selection)
    } detail: {
      detailView
        .navigationTitle("PersonaKit Studio")
    }
    .toolbar {
      if !sidebarIsVisible {
        ToolbarItem(placement: .navigation) {
          Button {
            toggleCustomSidebarVisibility()
          } label: {
            Label(sidebarToggleTitle, systemImage: "sidebar.leading")
          }
          .accessibilityLabel(sidebarToggleTitle)
          .accessibilityValue(sidebarIsVisible ? "Shown" : "Hidden")
          .help(sidebarToggleTitle)
        }
      }

      if let workspaceSummaryState {
        ToolbarItem(placement: .principal) {
          StudioWorkspaceSummaryView(
            state: workspaceSummaryState,
            onNavigate: { sidebarItem in
              navigateToWorkspaceSection(sidebarItem)
            },
            onRevealWorkspace: {
              revealLoadedWorkspace()
            }
          )
        }
      }

      if shouldShowInspectorToggle {
        ToolbarItem(placement: .primaryAction) {
          Button {
            showInspectorHelp()
          } label: {
            Label("Help", systemImage: "questionmark.circle")
          }
          .accessibilityLabel("Help")
          .help("Show Help in Inspector")
        }

        ToolbarItem(placement: .primaryAction) {
          Button {
            isInspectorPresented.toggle()
          } label: {
            Label("Inspector", systemImage: "sidebar.trailing")
          }
          .accessibilityLabel("Inspector")
          .accessibilityValue(isInspectorPresented ? "Shown" : "Hidden")
          .help(isInspectorPresented ? "Hide Inspector" : "Show Inspector")
        }
      }
    }
    .task {
      let previousWorkspaceURL = workspaceStore.workspaceURL
      workspaceStore.loadLaunchWorkspaceIfNeeded()

      if workspaceStore.workspaceURL != previousWorkspaceURL {
        recordCurrentWorkspaceIfLoaded()
      }
    }
    // Menu commands reach the focused window through these. A request made while no window was focused waits
    // in the store; `initial` lets a reopened window claim it, and claiming keeps a second window from also
    // acting on it.
    .focusedSceneValue(
      \.studioWindowActions,
      StudioWindowActions(
        navigate: { applyNavigationTarget($0) },
        presentAgentSetup: { isAgentSetupPresented = true }
      )
    )
    .onChange(of: workspaceStore.pendingNavigationTarget, initial: true) {
      if let target = workspaceStore.claimPendingNavigationTarget() {
        applyNavigationTarget(target)
      }
    }
    .onChange(of: workspaceStore.pendingAgentSetupRequest, initial: true) {
      if workspaceStore.claimAgentSetupRequest() {
        isAgentSetupPresented = true
      }
    }
    .onChange(of: workspaceStore.workspaceURL) { _, _ in
      // A global item keeps its identity across workspaces, so a carried-over selection would
      // never re-select the detail the store just cleared.
      selectedLibraryItemID = nil
    }
    .sheet(isPresented: $isAgentSetupPresented) {
      StudioAgentSetupSheetView(
        onDone: {
          isAgentSetupPresented = false
        }
      )
    }
  }

  @ViewBuilder
  private var detailView: some View {
    if workspaceStore.workspaceURL == nil {
      StudioWelcomeView(
        recentWorkspaces: recentWorkspaces,
        onOpenWorkspace: {
          openWorkspaceFromPicker()
        },
        onOpenRecentWorkspace: { workspace in
          openRecentWorkspace(workspace)
        },
        onRemoveRecentWorkspace: { workspace in
          removeRecentWorkspace(workspace)
        }
      )
    } else if let loadErrorMessage = workspaceStore.loadErrorMessage {
      if workspaceStore.canInitializeWorkspaceStructure {
        StudioWorkspaceInitializationView(
          loadErrorMessage: loadErrorMessage,
          onInitialize: {
            workspaceStore.initializeWorkspaceStructure()
          },
          onChooseAnotherFolder: {
            openWorkspaceFromPicker()
          }
        )
      } else {
        ContentUnavailableView(
          label: {
            Label("Workspace Load Failed", systemImage: "exclamationmark.triangle")
          },
          description: {
            Text(
              "\(loadErrorMessage) If Studio lost access to this folder, choose it again. Otherwise, choose a "
                + "different PersonaKit folder."
            )
          },
          actions: {
            Button("Choose Folder…") {
              openWorkspaceFromPicker()
            }
            .accessibilityLabel("Choose Folder…")
            .help("Choose Folder…")
          }
        )
      }
    } else {
      let activeSelection = selection ?? .sessions

      loadedWorkspaceView(activeSelection: activeSelection)
    }
  }

  private var recentWorkspaces: [StudioRecentWorkspace] {
    workspaceStore.recentWorkspaces
  }

  private var shouldShowInspectorToggle: Bool {
    workspaceStore.workspaceURL != nil && workspaceStore.loadErrorMessage == nil
  }

  private var inspectorModeBinding: Binding<StudioInspectorMode> {
    Binding(
      get: {
        StudioInspectorMode.resolved(rawValue: inspectorModeRawValue)
      },
      set: { mode in
        inspectorModeRawValue = mode.rawValue
      }
    )
  }

  private var sidebarIsVisible: Bool {
    sidebarVisibility != .detailOnly
  }

  private var sidebarToggleTitle: String {
    sidebarIsVisible ? "Hide Sidebar" : "Show Sidebar"
  }

  private func toggleCustomSidebarVisibility() {
    sidebarVisibility = sidebarIsVisible ? .detailOnly : .all
  }

  @ViewBuilder
  private func loadedWorkspaceView(
    activeSelection: SidebarItem
  ) -> some View {
    switch activeSelection {
    case .sessions:
      SessionsPanelView(
        workspaceStore: workspaceStore,
        searchText: searchTextBinding(for: .sessions),
        selectedSessionIDs: $selectedSessionIDs,
        isInspectorPresented: $isInspectorPresented,
        inspectorMode: inspectorModeBinding,
        onNavigate: { target in
          applyNavigationTarget(target)
        },
        onNavigateHelpLink: { link in
          applyHelpLink(link)
        }
      )

    case .personas,
      .directives,
      .kits,
      .skills:
      StudioLibraryPanelView(
        workspaceStore: workspaceStore,
        selection: activeSelection,
        items: libraryItems(for: activeSelection),
        searchText: searchTextBinding(for: activeSelection),
        selectedLibraryItemID: $selectedLibraryItemID,
        isInspectorPresented: $isInspectorPresented,
        inspectorMode: inspectorModeBinding,
        onNavigate: { target in
          applyNavigationTarget(target)
        },
        onNavigateHelpLink: { link in
          applyHelpLink(link)
        }
      )

    case .validationResults:
      StudioDiagnosticsPanelView(
        workspaceStore: workspaceStore,
        searchText: searchTextBinding(for: .validationResults),
        isInspectorPresented: $isInspectorPresented,
        inspectorMode: inspectorModeBinding,
        onNavigate: { target in
          applyNavigationTarget(target)
        }
      )
    }
  }

  private var workspaceSummaryState: StudioWorkspaceSummaryState? {
    guard
      let workspaceURL = workspaceStore.workspaceURL,
      workspaceStore.loadErrorMessage == nil
    else {
      return nil
    }

    return StudioWorkspaceSummaryState(
      workspaceURL: workspaceURL,
      snapshot: workspaceStore.snapshot,
      validation: workspaceStore.validation,
      validationErrorMessage: workspaceStore.validationErrorMessage
    )
  }

  private func libraryItems(for sidebarItem: SidebarItem) -> [WorkspaceListItem] {
    switch sidebarItem {
    case .personas:
      return workspaceStore.snapshot.personas
    case .directives:
      return workspaceStore.snapshot.directives
    case .kits:
      return workspaceStore.snapshot.kits
    case .skills:
      return workspaceStore.snapshot.skills
    default:
      return []
    }
  }

  private func applyNavigationTarget(_ target: StudioNavigationTarget) {
    var state = StudioRootNavigationState(
      selection: selection,
      selectedLibraryItemID: selectedLibraryItemID,
      selectedSessionIDs: selectedSessionIDs,
      searchTextBySidebarItem: searchTextBySidebarItem
    )

    state.apply(target)

    selection = state.selection
    selectedLibraryItemID = state.selectedLibraryItemID
    selectedSessionIDs = state.selectedSessionIDs
    searchTextBySidebarItem = state.searchTextBySidebarItem
  }

  private func applyHelpLink(_ link: StudioHelpLink) {
    applyNavigationTarget(
      StudioNavigationTarget(
        sidebarItem: link.destination,
        searchText: link.searchText ?? ""
      )
    )
  }

  private func showInspectorHelp() {
    inspectorModeRawValue = StudioInspectorMode.help.rawValue
    isInspectorPresented = true
  }

  private func navigateToWorkspaceSection(_ sidebarItem: SidebarItem) {
    selection = sidebarItem
    selectedLibraryItemID = nil
    searchTextBySidebarItem[sidebarItem] = ""
  }

  private func searchTextBinding(
    for sidebarItem: SidebarItem
  ) -> Binding<String> {
    Binding(
      get: {
        searchTextBySidebarItem[sidebarItem, default: ""]
      },
      set: { searchText in
        searchTextBySidebarItem[sidebarItem] = searchText
      }
    )
  }

  private func revealLoadedWorkspace() {
    guard let workspaceURL = workspaceStore.workspaceURL else {
      return
    }

    workspaceStore.revealInFinder(fileURL: workspaceURL)
  }

  private func openWorkspaceFromPicker() {
    workspaceStore.openWorkspacePickerAndRecordRecent()
  }

  private func openRecentWorkspace(_ workspace: StudioRecentWorkspace) {
    workspaceStore.openRecentWorkspace(workspace)
  }

  private func removeRecentWorkspace(_ workspace: StudioRecentWorkspace) {
    workspaceStore.removeRecentWorkspace(workspace)
  }

  private func recordCurrentWorkspaceIfLoaded() {
    workspaceStore.recordCurrentWorkspaceIfLoaded()
  }
}

enum SidebarItem: Hashable {
  case sessions
  case personas
  case directives
  case kits
  case skills
  case validationResults

  static let contractItems: [SidebarItem] = [
    .personas,
    .directives,
    .kits,
    .skills,
  ]

  var title: String {
    switch self {
    case .sessions:
      return "Sessions"
    case .personas:
      return "Personas"
    case .directives:
      return "Directives"
    case .kits:
      return "Kits"
    case .skills:
      return "Skills"
    case .validationResults:
      return "Validation Results"
    }
  }

  var systemImage: String {
    switch self {
    case .sessions:
      return "clock.arrow.circlepath"
    case .personas:
      return "person.2"
    case .directives:
      return "list.bullet.rectangle.portrait"
    case .kits:
      return "shippingbox"
    case .skills:
      return "hammer"
    case .validationResults:
      return "checklist"
    }
  }

  init(section: StudioLaunchSection) {
    switch section {
    case .directives:
      self = .directives
    case .kits:
      self = .kits
    case .personas:
      self = .personas
    case .sessions:
      self = .sessions
    case .skills:
      self = .skills
    case .validationResults:
      self = .validationResults
    }
  }
}
