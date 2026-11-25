import ContextCore
import ContextWorkspaceCore
import Foundation

/// Package-scoped async operation coordinator used by Studio workspace owners.
package actor WorkspaceOperationRunner {
  private let snapshotBuilder: any WorkspaceSnapshotBuilding
  private let workspaceValidator: any WorkspaceValidating
  private let sessionManager: any WorkspaceSessionManaging
  private let libraryEntityManager: any WorkspaceLibraryEntityManaging
  private let sessionPreviewManager: any WorkspaceSessionPreviewManaging
  private let sessionMapBuilder: any WorkspaceSessionMapBuilding
  private let workspaceRelationshipMapBuilder: any WorkspaceRelationshipMapBuilding
  private let remover: any WorkspaceRemoving
  private let removalLibraryLoader: any WorkspaceRemovalLibraryLoading

  package init(
    snapshotBuilder: any WorkspaceSnapshotBuilding,
    workspaceValidator: any WorkspaceValidating,
    sessionManager: any WorkspaceSessionManaging,
    libraryEntityManager: any WorkspaceLibraryEntityManaging,
    sessionPreviewManager: any WorkspaceSessionPreviewManaging,
    sessionMapBuilder: any WorkspaceSessionMapBuilding,
    workspaceRelationshipMapBuilder: any WorkspaceRelationshipMapBuilding,
    remover: any WorkspaceRemoving = WorkspaceRemover(),
    removalLibraryLoader: any WorkspaceRemovalLibraryLoading = WorkspaceRemovalLibraryLoader()
  ) {
    self.snapshotBuilder = snapshotBuilder
    self.workspaceValidator = workspaceValidator
    self.sessionManager = sessionManager
    self.libraryEntityManager = libraryEntityManager
    self.sessionPreviewManager = sessionPreviewManager
    self.sessionMapBuilder = sessionMapBuilder
    self.workspaceRelationshipMapBuilder = workspaceRelationshipMapBuilder
    self.remover = remover
    self.removalLibraryLoader = removalLibraryLoader
  }

  package func loadSnapshot(workspaceURL: URL) throws -> WorkspaceSnapshot {
    try snapshotBuilder.build(workspaceURL: workspaceURL)
  }

  package func validate(workspaceURL: URL) throws -> WorkspaceValidationSnapshot {
    try workspaceValidator.validate(workspaceURL: workspaceURL)
  }

  package func loadSessionDraft(fileURL: URL) throws -> WorkspaceSessionDraft {
    try sessionManager.loadDraft(fileURL: fileURL)
  }

  package func saveSession(
    workspaceURL: URL,
    draft: WorkspaceSessionDraft,
    originalSessionID: String?,
    validPersonaIDs: Set<String>,
    validDirectiveIDs: Set<String>,
    validKitIDs: Set<String>
  ) throws -> String {
    try sessionManager.saveSession(
      workspaceURL: workspaceURL,
      draft: draft,
      originalSessionID: originalSessionID,
      validPersonaIDs: validPersonaIDs,
      validDirectiveIDs: validDirectiveIDs,
      validKitIDs: validKitIDs
    )
  }

  package func loadLibraryItemRawJSON(fileURL: URL) throws -> String {
    try libraryEntityManager.loadRawJSON(fileURL: fileURL)
  }

  package func validateLibraryItemRawJSON(
    _ rawJSON: String,
    itemID: String,
    entityType: WorkspaceLibraryEntityType
  ) throws {
    try libraryEntityManager.validateRawJSON(
      rawJSON,
      entityType: entityType,
      expectedID: itemID
    )
  }

  package func saveLibraryItemRawJSON(
    workspaceURL: URL,
    itemID: String,
    rawJSON: String,
    entityType: WorkspaceLibraryEntityType
  ) throws {
    try libraryEntityManager.saveRawJSON(
      workspaceURL: workspaceURL,
      itemID: itemID,
      rawJSON: rawJSON,
      entityType: entityType
    )
  }

  package func copyLibraryItemToProject(
    workspaceURL: URL,
    item: WorkspaceListItem,
    entityType: WorkspaceLibraryEntityType
  ) throws {
    try libraryEntityManager.copyGlobalItemToProject(
      workspaceURL: workspaceURL,
      item: item,
      entityType: entityType
    )
  }

  package func loadSessionPreview(
    workspaceURL: URL,
    session: WorkspaceSessionListItem
  ) throws -> String {
    try sessionPreviewManager.loadPreview(
      workspaceURL: workspaceURL,
      session: session
    )
  }

  package func exportSessionPreview(
    _ preview: String,
    to destinationURL: URL
  ) throws {
    try sessionPreviewManager.exportPreview(
      preview,
      to: destinationURL
    )
  }

  package func loadSessionMap(
    workspaceURL: URL,
    sessionId: String,
    personaId: String,
    directiveId: String,
    kitOverrides: [String]
  ) throws -> WorkspaceSessionMap {
    try sessionMapBuilder.build(
      workspaceURL: workspaceURL,
      sessionId: sessionId,
      personaId: personaId,
      directiveId: directiveId,
      kitOverrides: kitOverrides
    )
  }

  package func loadWorkspaceRelationshipMap(workspaceURL: URL) throws -> WorkspaceSessionMap {
    try workspaceRelationshipMapBuilder.build(workspaceURL: workspaceURL)
  }

  package func loadRemovalLibrary(workspaceURL: URL) throws -> WorkspaceRemovalLibrary {
    try removalLibraryLoader.load(workspaceURL: workspaceURL)
  }

  package func removalFingerprint(of plan: RemovalPlan, scopes: ScopeSet) throws -> String {
    try remover.fingerprint(of: plan, scopes: scopes)
  }

  /// Applies `request` against a library loaded fresh for this call, never a cached one.
  package func applyRemoval(
    _ request: RemovalRequest,
    reviewedPlan: RemovalPlan,
    expectedFingerprint: String,
    workspaceURL: URL
  ) throws -> RemovalReceipt {
    let library = try removalLibraryLoader.load(workspaceURL: workspaceURL)
    return try remover.apply(
      request,
      reviewedPlan: reviewedPlan,
      library: library,
      expectedFingerprint: expectedFingerprint
    )
  }

  package func restoreRemoval(_ receipt: RemovalReceipt) throws {
    try remover.restore(receipt)
  }
}
