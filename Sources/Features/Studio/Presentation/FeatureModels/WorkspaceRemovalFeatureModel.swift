import ContextCore
import ContextWorkspaceCore
import Foundation
import Observation
import StudioFoundation

/// Feature-owned removal model used by `WorkspaceStore`.
///
/// Owns the removal sheet (the request, its plan, and the plan's fingerprint) and the receipt behind the Undo
/// banner. The library is loaded fresh when the sheet opens and again inside Apply; the store's snapshot is never
/// used. The receipt lives in memory only.
@Observable
@MainActor
final class WorkspaceRemovalFeatureModel {
  @ObservationIgnored private let operationRunner: WorkspaceOperationRunner
  /// The library the sheet's plan came from.
  @ObservationIgnored private var library: WorkspaceRemovalLibrary?
  /// Loads the library and fingerprints the plan, or fingerprints a re-plan.
  @ObservationIgnored private var planTask: Task<Void, Never>?
  @ObservationIgnored private var applyTask: Task<Void, Never>?
  @ObservationIgnored private var restoreTask: Task<Void, Never>?
  /// Bumped on every plan change, so a fingerprint for an older plan never lands on a newer one.
  @ObservationIgnored private var planGeneration = 0

  private(set) var sheet: WorkspaceRemovalSheetState?
  private(set) var undo: WorkspaceRemovalUndoState?

  init(operationRunner: WorkspaceOperationRunner) {
    self.operationRunner = operationRunner
  }

  // MARK: - Sheet

  /// Opens the sheet to remove `sessions`, each one a root, with cleanup on. Every session must be project scope.
  func presentSessionRemoval(
    _ sessions: [WorkspaceSessionListItem],
    workspaceURL: URL?
  ) {
    guard !sessions.isEmpty,
      sessions.allSatisfy({ $0.sourceScope == .project }),
      let workspaceURL = workspaceURL?.standardizedFileURL,
      sheet?.isApplying != true
    else {
      return
    }

    sheet = WorkspaceRemovalSheetState(
      workspaceURL: workspaceURL,
      request: RemovalRequest(roots: Set(sessions.map { ReferenceNode(type: .session, id: $0.id) }))
    )
    reloadLibrary()
  }

  /// Flips `node`'s checkbox and re-plans. Locked rows don't change.
  func toggleRow(_ node: ReferenceNode) {
    guard let sheet, sheet.canEdit,
      let row = sheet.rows.first(where: { $0.node == node }),
      let request = WorkspaceRemovalSheetState.request(sheet.request, toggling: row)
    else {
      return
    }

    replan(request)
  }

  /// Sets "Also remove what nothing else will use" and re-plans.
  func setCleanup(_ cleanup: Bool) {
    guard var request = sheet?.request, sheet?.isApplying == false, request.cleanup != cleanup else {
      return
    }

    request.cleanup = cleanup
    replan(request)
  }

  /// Closes the sheet. Ignored while Apply runs, so a removal that lands always keeps its receipt.
  func cancel() {
    guard sheet?.isApplying != true else {
      return
    }

    closeSheet()
  }

  /// Applies the reviewed plan against a freshly loaded library. On success the sheet closes, `onRemoved` gets
  /// the removed nodes, and the workspace reloads. When the library or its files changed, the sheet stays open,
  /// shows why, and re-plans.
  func apply(
    onWorkspaceMutation: @MainActor @escaping () -> Void,
    onRemoved: @MainActor @escaping ([ReferenceNode]) -> Void
  ) {
    guard var sheet, sheet.canApply, let plan = sheet.plan, let fingerprint = sheet.fingerprint else {
      return
    }

    sheet.isApplying = true
    sheet.applyErrorMessage = nil
    self.sheet = sheet
    planTask?.cancel()

    let request = sheet.request
    let workspaceURL = sheet.workspaceURL
    applyTask = Task {
      do {
        let receipt = try await operationRunner.applyRemoval(
          request,
          reviewedPlan: plan,
          expectedFingerprint: fingerprint,
          workspaceURL: workspaceURL
        )
        guard !Task.isCancelled else {
          return
        }

        let removed = plan.removals.map(\.node)
        applyTask = nil
        closeSheet()
        undo = WorkspaceRemovalUndoState(receipt: receipt, removed: removed)
        onRemoved(removed)
        onWorkspaceMutation()
      } catch {
        guard !Task.isCancelled else {
          return
        }

        applyTask = nil
        self.sheet?.isApplying = false
        self.sheet?.applyErrorMessage = error.localizedDescription

        if Self.isStale(error) {
          reloadLibrary()
        }
      }
    }
  }

  private static func isStale(_ error: any Error) -> Bool {
    switch error as? WorkspaceRemovalError {
    case .planChanged, .fingerprintMismatch:
      return true
    default:
      return false
    }
  }

  /// Loads the library, plans the current request against it, and fingerprints the plan.
  private func reloadLibrary() {
    guard var sheet else {
      return
    }

    planGeneration += 1
    let generation = planGeneration
    planTask?.cancel()
    library = nil
    sheet.plan = nil
    sheet.fingerprint = nil
    sheet.isLoading = true
    sheet.errorMessage = nil
    self.sheet = sheet

    let workspaceURL = sheet.workspaceURL
    planTask = Task {
      let library: WorkspaceRemovalLibrary
      do {
        library = try await operationRunner.loadRemovalLibrary(workspaceURL: workspaceURL)
      } catch {
        guard generation == planGeneration, !Task.isCancelled else {
          return
        }

        self.sheet?.isLoading = false
        self.sheet?.errorMessage = error.localizedDescription
        return
      }

      guard generation == planGeneration, !Task.isCancelled, let request = self.sheet?.request else {
        return
      }

      self.library = library
      let plan = Self.plan(request, library: library)
      self.sheet?.plan = plan
      self.sheet?.isLoading = false
      await fingerprint(plan, scopes: library.scopes, generation: generation)
    }
  }

  /// Re-plans `request` against the loaded library and fingerprints the new plan off the main actor.
  private func replan(_ request: RemovalRequest) {
    guard var sheet else {
      return
    }

    sheet.request = request
    guard let library else {
      // Still loading, or the load failed: a load in flight plans whatever request is current when it lands.
      self.sheet = sheet
      return
    }

    planGeneration += 1
    let generation = planGeneration
    planTask?.cancel()
    sheet.fingerprint = nil
    sheet.errorMessage = nil
    sheet.applyErrorMessage = nil

    let plan = Self.plan(request, library: library)
    sheet.plan = plan
    self.sheet = sheet

    planTask = Task {
      await fingerprint(plan, scopes: library.scopes, generation: generation)
    }
  }

  private func fingerprint(_ plan: RemovalPlan, scopes: ScopeSet, generation: Int) async {
    do {
      let fingerprint = try await operationRunner.removalFingerprint(of: plan, scopes: scopes)
      guard generation == planGeneration, !Task.isCancelled else {
        return
      }

      sheet?.fingerprint = fingerprint
    } catch {
      guard generation == planGeneration, !Task.isCancelled else {
        return
      }

      sheet?.errorMessage = error.localizedDescription
    }
  }

  private static func plan(_ request: RemovalRequest, library: WorkspaceRemovalLibrary) -> RemovalPlan {
    RemovalPlanner.plan(
      request,
      registry: library.registry,
      sessions: library.sessions,
      provenance: library.provenance
    )
  }

  private func closeSheet() {
    planGeneration += 1
    planTask?.cancel()
    planTask = nil
    library = nil
    sheet = nil
  }

  // MARK: - Undo

  /// Restores the last removal and reloads. A conflict keeps the banner and shows why.
  func undoLastRemoval(onWorkspaceMutation: @MainActor @escaping () -> Void) {
    guard var undo, !undo.isRestoring else {
      return
    }

    undo.isRestoring = true
    undo.errorMessage = nil
    self.undo = undo

    let receipt = undo.receipt
    restoreTask = Task {
      do {
        try await operationRunner.restoreRemoval(receipt)
        guard !Task.isCancelled else {
          return
        }

        restoreTask = nil
        if self.undo?.receipt == receipt {
          self.undo = nil
        }
        onWorkspaceMutation()
      } catch {
        guard !Task.isCancelled, self.undo?.receipt == receipt else {
          return
        }

        restoreTask = nil
        self.undo?.isRestoring = false
        self.undo?.errorMessage = error.localizedDescription
      }
    }
  }

  /// Drops the receipt. Ignored while a restore runs, so its outcome is always reported.
  func dismissUndo() {
    guard undo?.isRestoring != true else {
      return
    }

    undo = nil
  }

  /// Clears the sheet and the receipt when the workspace changes.
  func reset() {
    applyTask?.cancel()
    applyTask = nil
    restoreTask?.cancel()
    restoreTask = nil
    closeSheet()
    undo = nil
  }
}
