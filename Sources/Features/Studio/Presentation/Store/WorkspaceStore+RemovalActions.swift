import ContextCore
import ContextWorkspaceCore
import Foundation
import StudioFoundation

extension WorkspaceStore {
  var removalSheet: WorkspaceRemovalSheetState? {
    removalFeatureModel.sheet
  }

  var removalUndo: WorkspaceRemovalUndoState? {
    removalFeatureModel.undo
  }

  /// Opens the removal sheet with every one of `sessions` as a root.
  func presentSessionRemoval(_ sessions: [WorkspaceSessionListItem]) {
    removalFeatureModel.presentSessionRemoval(sessions, workspaceURL: workspaceURL)
  }

  func toggleRemovalRow(_ node: ReferenceNode) {
    removalFeatureModel.toggleRow(node)
  }

  func setRemovalCleanup(_ cleanup: Bool) {
    removalFeatureModel.setCleanup(cleanup)
  }

  func cancelRemoval() {
    removalFeatureModel.cancel()
  }

  /// Applies the reviewed removal; `onRemoved` gets the removed nodes before the workspace reloads.
  func applyRemoval(onRemoved: @MainActor @escaping ([ReferenceNode]) -> Void = { _ in }) {
    removalFeatureModel.apply(
      onWorkspaceMutation: { self.loadWorkspace() },
      onRemoved: onRemoved
    )
  }

  func undoLastRemoval() {
    removalFeatureModel.undoLastRemoval(onWorkspaceMutation: { self.loadWorkspace() })
  }

  func dismissRemovalUndo() {
    removalFeatureModel.dismissUndo()
  }
}
