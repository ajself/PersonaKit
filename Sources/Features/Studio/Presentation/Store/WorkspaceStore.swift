import ContextCore
import ContextWorkspaceCore
import Foundation
import Observation
import StudioFoundation

/// Main-actor workspace state owner for Studio view rendering.
@Observable
@MainActor
public final class WorkspaceStore {
  var workspaceURL: URL? {
    didSet {
      let standardizedOldWorkspaceURL = oldValue?.standardizedFileURL

      guard let workspaceURL else {
        guard standardizedOldWorkspaceURL != nil else {
          return
        }

        loadFeatureModel.stopWatching()
        libraryFeatureModel.resetState()
        sessionEditorFeatureModel.reset()
        removalFeatureModel.reset()
        sessionFeatureModel.clearPreview()
        sessionFeatureModel.clearPreviewActionMessage()
        sessionFeatureModel.clearMap()
        sessionFeatureModel.clearDraftMap()
        return
      }

      let standardizedWorkspaceURL = workspaceURL.standardizedFileURL

      if standardizedWorkspaceURL != workspaceURL {
        self.workspaceURL = standardizedWorkspaceURL
      }

      guard standardizedOldWorkspaceURL != standardizedWorkspaceURL else {
        return
      }

      // The next successful load starts watching the new workspace.
      loadFeatureModel.stopWatching()
      libraryFeatureModel.resetState()
      sessionEditorFeatureModel.reset()
      removalFeatureModel.reset()
      sessionFeatureModel.clearPreviewActionMessage()
      sessionFeatureModel.clearDraftMap()
    }
  }
  var snapshot: WorkspaceSnapshot = .empty
  /// The reload the in-flight snapshot load answers, cleared when it lands. A load that
  /// supersedes it folds it in, so the files it carried still reach the reload handlers.
  @ObservationIgnored var inFlightReloadTrigger: WorkspaceReloadTrigger?
  var loadErrorMessage: String?
  var canInitializeWorkspaceStructure = false
  /// A Set Up Agents request made while no window was focused; the first window to claim it shows the sheet.
  var pendingAgentSetupRequest = false
  /// A destination requested while no window was focused; the first window to claim it applies it.
  var pendingNavigationTarget: StudioNavigationTarget?
  var validation: WorkspaceValidationSnapshot {
    get {
      validationFeatureModel.validation
    }

    set {
      validationFeatureModel.validation = newValue
    }
  }

  var validationErrorMessage: String? {
    get {
      validationFeatureModel.validationErrorMessage
    }

    set {
      validationFeatureModel.validationErrorMessage = newValue
    }
  }
  var sessionPreview: String {
    get {
      sessionFeatureModel.preview
    }

    set {
      sessionFeatureModel.preview = newValue
    }
  }

  var sessionPreviewErrorMessage: String? {
    sessionFeatureModel.previewErrorMessage
  }

  var isLoadingSessionPreview: Bool {
    sessionFeatureModel.isLoadingPreview
  }
  var sessionMap: WorkspaceSessionMap? {
    sessionFeatureModel.map
  }

  var sessionMapErrorMessage: String? {
    sessionFeatureModel.mapErrorMessage
  }

  var isLoadingSessionMap: Bool {
    sessionFeatureModel.isLoadingMap
  }

  var draftSessionMap: WorkspaceSessionMap? {
    sessionFeatureModel.draftMap
  }

  var draftSessionMapErrorMessage: String? {
    sessionFeatureModel.draftMapErrorMessage
  }

  var isLoadingDraftSessionMap: Bool {
    sessionFeatureModel.isLoadingDraftMap
  }
  var libraryActionMessage: String? {
    libraryFeatureModel.actionMessage
  }

  var libraryActionIsError: Bool {
    libraryFeatureModel.actionIsError
  }

  var isLoadingLibraryEditor: Bool {
    libraryFeatureModel.isLoadingEditor
  }

  var libraryRawJSONEditorPresentation: WorkspaceLibraryEditorPresentation? {
    libraryFeatureModel.rawJSONEditorPresentation
  }

  var libraryPersonaEditorPresentation: PersonaEditorPresentation? {
    libraryFeatureModel.personaEditorPresentation
  }

  var libraryDetail: StudioLibraryDetailState {
    libraryFeatureModel.detail
  }

  var libraryUsageLoadErrorMessage: String? {
    libraryFeatureModel.usageGraphLoadErrorMessage
  }

  /// See ``WorkspaceLibraryFeatureModel/usedBy(kind:id:)``.
  func libraryItemUsers(
    kind: WorkspaceSessionMapNodeKind,
    id: String
  ) -> [WorkspaceSessionMapNode]? {
    libraryFeatureModel.usedBy(kind: kind, id: id)
  }

  var sessionPreviewActionMessage: String? {
    sessionFeatureModel.previewActionMessage
  }

  var sessionPreviewActionIsError: Bool {
    sessionFeatureModel.previewActionIsError
  }

  var sessionEditorPresentation: SessionEditorPresentation? {
    sessionEditorFeatureModel.editorPresentation
  }

  var isLoadingSessionDraft: Bool {
    sessionEditorFeatureModel.isLoadingDraft
  }

  var sessionActionErrorMessage: String? {
    sessionEditorFeatureModel.actionErrorMessage
  }

  let loadFeatureModel: WorkspaceLoadFeatureModel
  let systemFeatureModel: WorkspaceSystemFeatureModel
  let libraryFeatureModel: WorkspaceLibraryFeatureModel
  let sessionEditorFeatureModel: WorkspaceSessionEditorFeatureModel
  let removalFeatureModel: WorkspaceRemovalFeatureModel
  let sessionFeatureModel: WorkspaceSessionFeatureModel
  let validationFeatureModel: WorkspaceValidationFeatureModel
  var recentWorkspacesFeatureModel: StudioRecentWorkspacesFeatureModel
  // Backs the global scope read by this store's builders/validator. Non-nil only on the
  // launch-configured path.
  let globalScopeProvider: WorkspaceGlobalScopeProvider?

  public convenience init(
    snapshotBuilder: any WorkspaceSnapshotBuilding = WorkspaceSnapshotBuilder(),
    workspaceValidator: any WorkspaceValidating = WorkspaceValidator(),
    sessionManager: any WorkspaceSessionManaging = WorkspaceSessionManager(),
    libraryEntityManager: (any WorkspaceLibraryEntityManaging)? = nil,
    sessionPreviewManager: (any WorkspaceSessionPreviewManaging)? = nil,
    sessionMapBuilder: (any WorkspaceSessionMapBuilding)? = nil,
    workspaceRelationshipMapBuilder: (any WorkspaceRelationshipMapBuilding)? = nil,
    workspaceInitializer: WorkspaceInitializer = WorkspaceInitializer(),
    workspacePicker: any WorkspacePicking = WorkspacePickerClient(),
    previewExportDestinationPicker: any PreviewExportDestinationPicking =
      PreviewExportDestinationPickerClient(),
    pasteboardWriter: any PasteboardWriting = PasteboardClient(),
    fileRevealer: any FileRevealing = FileRevealerClient(),
    globalScopeProvider: WorkspaceGlobalScopeProvider? = nil
  ) {
    self.init(
      snapshotBuilder: snapshotBuilder,
      workspaceValidator: workspaceValidator,
      sessionManager: sessionManager,
      libraryEntityManager: libraryEntityManager,
      sessionPreviewManager: sessionPreviewManager,
      sessionMapBuilder: sessionMapBuilder,
      workspaceRelationshipMapBuilder: workspaceRelationshipMapBuilder,
      workspaceInitializer: workspaceInitializer,
      workspacePicker: workspacePicker,
      previewExportDestinationPicker: previewExportDestinationPicker,
      pasteboardWriter: pasteboardWriter,
      fileRevealer: fileRevealer,
      globalScopeProvider: globalScopeProvider,
      fileEventSource: nil,
      liveReloadClock: ContinuousClock()
    )
  }

  init(
    snapshotBuilder: any WorkspaceSnapshotBuilding = WorkspaceSnapshotBuilder(),
    workspaceValidator: any WorkspaceValidating = WorkspaceValidator(),
    sessionManager: any WorkspaceSessionManaging = WorkspaceSessionManager(),
    libraryEntityManager: (any WorkspaceLibraryEntityManaging)? = nil,
    sessionPreviewManager: (any WorkspaceSessionPreviewManaging)? = nil,
    sessionMapBuilder: (any WorkspaceSessionMapBuilding)? = nil,
    workspaceRelationshipMapBuilder: (any WorkspaceRelationshipMapBuilding)? = nil,
    workspaceInitializer: WorkspaceInitializer = WorkspaceInitializer(),
    workspacePicker: any WorkspacePicking = WorkspacePickerClient(),
    previewExportDestinationPicker: any PreviewExportDestinationPicking =
      PreviewExportDestinationPickerClient(),
    pasteboardWriter: any PasteboardWriting = PasteboardClient(),
    fileRevealer: any FileRevealing = FileRevealerClient(),
    globalScopeProvider: WorkspaceGlobalScopeProvider? = nil,
    remover: any WorkspaceRemoving = WorkspaceRemover(),
    removalLibraryLoader: (any WorkspaceRemovalLibraryLoading)? = nil,
    fileEventSource: (any WorkspaceFileEventStreaming)?,
    liveReloadClock: any Clock<Duration>
  ) {
    self.globalScopeProvider = globalScopeProvider

    let resolvedLibraryEntityManager =
      libraryEntityManager
      ?? WorkspaceLibraryEntityManager()

    let resolvedSessionPreviewManager =
      sessionPreviewManager
      ?? WorkspaceSessionPreviewManager(sessionManager: sessionManager)
    let resolvedSessionMapBuilder =
      sessionMapBuilder
      ?? WorkspaceSessionMapBuilder()
    let resolvedWorkspaceRelationshipMapBuilder =
      workspaceRelationshipMapBuilder
      ?? WorkspaceRelationshipMapBuilder()

    let operationRunner = WorkspaceOperationRunner(
      snapshotBuilder: snapshotBuilder,
      workspaceValidator: workspaceValidator,
      sessionManager: sessionManager,
      libraryEntityManager: resolvedLibraryEntityManager,
      sessionPreviewManager: resolvedSessionPreviewManager,
      sessionMapBuilder: resolvedSessionMapBuilder,
      workspaceRelationshipMapBuilder: resolvedWorkspaceRelationshipMapBuilder,
      remover: remover,
      removalLibraryLoader: removalLibraryLoader
        ?? globalScopeProvider.map { WorkspaceRemovalLibraryLoader(globalScopeProvider: $0) }
        ?? WorkspaceRemovalLibraryLoader()
    )
    self.loadFeatureModel = WorkspaceLoadFeatureModel(
      operationRunner: operationRunner,
      fileEventSource: fileEventSource,
      clock: liveReloadClock
    )
    self.systemFeatureModel = WorkspaceSystemFeatureModel(
      workspacePicker: workspacePicker,
      workspaceInitializer: workspaceInitializer,
      fileRevealer: fileRevealer
    )
    self.libraryFeatureModel = WorkspaceLibraryFeatureModel(operationRunner: operationRunner)
    self.sessionEditorFeatureModel = WorkspaceSessionEditorFeatureModel(
      operationRunner: operationRunner
    )
    self.removalFeatureModel = WorkspaceRemovalFeatureModel(operationRunner: operationRunner)
    self.sessionFeatureModel = WorkspaceSessionFeatureModel(
      operationRunner: operationRunner,
      previewExportDestinationPicker: previewExportDestinationPicker,
      pasteboardWriter: pasteboardWriter
    )
    self.validationFeatureModel = WorkspaceValidationFeatureModel(
      operationRunner: operationRunner
    )
    self.recentWorkspacesFeatureModel = StudioRecentWorkspacesFeatureModel()
  }

}
