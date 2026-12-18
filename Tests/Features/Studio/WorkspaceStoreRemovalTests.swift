import ContextCore
import ContextWorkspaceCore
import Foundation
import StudioFoundation
import Testing

@testable import StudioFeatures

/// Removal flows through the store on a temp-dir workspace, with the Trash injected.
@Suite(.serialized)
@MainActor
struct WorkspaceStoreRemovalTests {
  private let pairDev = ReferenceNode(type: .session, id: "pair-dev")
  private let soloDev = ReferenceNode(type: .session, id: "solo-dev")
  private let persona = ReferenceNode(type: .persona, id: "solo-developer")
  private let directive = ReferenceNode(type: .directive, id: "small-cli-change")

  @Test
  func theSheetRemovesOnlyTheSessionAndRetainsWhatTheOtherSessionUses() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)

    try await openSheet(store, for: "pair-dev")
    let sheet = try #require(store.removalSheet)

    #expect(sheet.request == RemovalRequest(roots: [pairDev]))
    #expect(sheet.rows.map(\.node) == [pairDev, persona, directive])
    #expect(sheet.rows.map(\.isRemoved) == [true, false, false])
    #expect(sheet.rows.map(\.reasonText) == ["Selected", "Used by session solo-dev", "Used by session solo-dev"])
    #expect(sheet.canApply)
  }

  @Test
  func applyMovesFilesIntoTheInjectedTrashAndReloads() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)

    var removed: [ReferenceNode] = []
    try await openSheet(store, for: "pair-dev")
    store.applyRemoval { removed = $0 }
    await waitFor { store.removalUndo != nil && !store.snapshot.sessions.contains { $0.id == "pair-dev" } }

    #expect(store.removalSheet == nil)
    #expect(removed == [pairDev])
    #expect(!FileManager.default.fileExists(atPath: workspace.pairDevSessionURL.path))
    let trashed = try #require(store.removalUndo?.receipt.trashed.first)
    #expect(store.removalUndo?.receipt.trashed.count == 1)
    #expect(trashed.originalURL.standardizedFileURL == workspace.pairDevSessionURL.standardizedFileURL)
    #expect(trashed.trashURL.deletingLastPathComponent().standardizedFileURL == workspace.trashURL.standardizedFileURL)
    #expect(try Data(contentsOf: trashed.trashURL) == RemovalTestWorkspace.pairDevJSON)
    #expect(store.removalUndo?.message == "Moved session pair-dev to the Trash.")
  }

  @Test
  func undoRestoresTheOriginalBytesAndReloads() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    try await applyPairDevRemoval(store)

    store.undoLastRemoval()
    await waitFor { store.removalUndo == nil && store.snapshot.sessions.contains { $0.id == "pair-dev" } }

    #expect(try Data(contentsOf: workspace.pairDevSessionURL) == RemovalTestWorkspace.pairDevJSON)
  }

  @Test
  func aFileEditedBetweenOpenAndApplyIsRefusedThenReplanned() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)

    try await openSheet(store, for: "pair-dev")
    let reviewedFingerprint = try #require(store.removalSheet?.fingerprint)
    let edited = RemovalTestWorkspace.pairDevJSON + Data("\n".utf8)
    try edited.write(to: workspace.pairDevSessionURL)

    store.applyRemoval()
    await waitFor {
      guard let sheet = store.removalSheet else { return false }
      return sheet.applyErrorMessage != nil && sheet.fingerprint != nil && !sheet.isApplying
    }

    let sheet = try #require(store.removalSheet)
    let mismatch = WorkspaceRemovalError.fingerprintMismatch(expected: "", actual: "")
    #expect(sheet.applyErrorMessage == mismatch.errorDescription)
    #expect(sheet.fingerprint != reviewedFingerprint)
    #expect(sheet.canApply)
    #expect(store.removalUndo == nil)
    #expect(try Data(contentsOf: workspace.pairDevSessionURL) == edited)
    #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.trashURL.path).isEmpty)
  }

  @Test
  func aRestoreConflictKeepsTheBannerAndShowsWhy() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    try await applyPairDevRemoval(store)

    try Data("{}".utf8).write(to: workspace.pairDevSessionURL)
    store.undoLastRemoval()
    await waitFor { store.removalUndo?.errorMessage != nil }

    let undo = try #require(store.removalUndo)
    #expect(!undo.isRestoring)
    #expect(undo.errorMessage?.hasPrefix("Can't undo the removal") == true)
    #expect(try Data(contentsOf: workspace.pairDevSessionURL) == Data("{}".utf8))
  }

  @Test
  func dismissingTheBannerClearsTheReceipt() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    try await applyPairDevRemoval(store)

    store.dismissRemovalUndo()

    #expect(store.removalUndo == nil)
  }

  @Test
  func switchingWorkspaceClearsTheReceipt() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    try await applyPairDevRemoval(store)

    store.workspaceURL = workspace.rootURL

    #expect(store.removalUndo == nil)
  }

  @Test
  func togglingARowReplansAndRefingerprints() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    try await openSheet(store, for: "pair-dev")

    store.toggleRemovalRow(pairDev)

    let sheet = try #require(store.removalSheet)
    #expect(sheet.request.keep == [pairDev])
    #expect(sheet.rows.first { $0.node == pairDev }?.reason == .keptByUser)
    #expect(sheet.plan?.removals.isEmpty == true)
    #expect(!sheet.canApply)
    await waitFor { store.removalSheet?.fingerprint != nil }

    store.toggleRemovalRow(persona)
    #expect(store.removalSheet?.request.keep == [pairDev])
  }

  @Test
  func aLiveReloadLeavesTheSheetOpen() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    try await openSheet(store, for: "pair-dev")
    let sheet = store.removalSheet

    store.reloadWorkspaceAfterExternalChange(changedFileURLs: [workspace.pairDevSessionURL])
    store.loadWorkspace()
    await waitFor { store.inFlightReloadTrigger == nil }

    #expect(store.removalSheet == sheet)
  }

  @Test
  func aLoaderErrorShowsInTheSheetAndDisablesApply() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(
      workspace,
      removalLibraryLoader: StubRemovalLibraryLoader { _ in
        throw RemovalTestFailure(message: "Library failed to load.")
      }
    )

    store.presentSessionRemoval([try pairDevItem(store)])
    await waitFor { store.removalSheet?.isLoading == false }

    let sheet = try #require(store.removalSheet)
    #expect(sheet.errorMessage == "Library failed to load.")
    #expect(sheet.plan == nil)
    #expect(!sheet.canApply)
  }

  @Test
  func aFingerprintErrorShowsInTheSheetAndDisablesApply() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace, remover: FingerprintFailingRemover(base: workspace.remover))

    store.presentSessionRemoval([try pairDevItem(store)])
    await waitFor { store.removalSheet?.errorMessage != nil }

    let sheet = try #require(store.removalSheet)
    #expect(sheet.errorMessage == "Fingerprint failed.")
    #expect(sheet.plan?.isApplicable == true)
    #expect(sheet.fingerprint == nil)
    #expect(!sheet.canApply)
  }

  @Test
  func changingCleanupWhileTheLibraryLoadsPlansWithTheNewSetting() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let gate = BlockingCallGate()
    let liveLoader = WorkspaceRemovalLibraryLoader(
      globalScopeProvider: WorkspaceGlobalScopeProvider(initialURL: nil, fallback: { nil })
    )
    let store = try await loadedStore(
      workspace,
      removalLibraryLoader: StubRemovalLibraryLoader { workspaceURL in
        if gate.markStarted() == 1 {
          gate.waitUntilReleased()
        }
        return try liveLoader.load(workspaceURL: workspaceURL)
      }
    )

    store.presentSessionRemoval([try pairDevItem(store)])
    await waitFor { gate.hasStarted }
    store.setRemovalCleanup(false)
    gate.release()
    await waitFor { store.removalSheet?.fingerprint != nil }

    let sheet = try #require(store.removalSheet)
    #expect(sheet.request.cleanup == false)
    #expect(sheet.plan?.removals.map(\.node) == [pairDev])
    #expect(sheet.canApply)

    let fingerprint = sheet.fingerprint
    store.setRemovalCleanup(true)
    #expect(store.removalSheet?.request.cleanup == true)
    #expect(store.removalSheet?.fingerprint == nil)
    await waitFor { store.removalSheet?.fingerprint != nil }
    #expect(store.removalSheet?.fingerprint == fingerprint)
  }

  @Test
  func aFingerprintForAnOlderPlanNeverLandsOnANewerOne() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let gate = BlockingCallGate()
    let store = try await loadedStore(
      workspace,
      remover: FirstFingerprintBlockingRemover(base: workspace.remover, gate: gate)
    )

    store.presentSessionRemoval([try pairDevItem(store)])
    await waitFor { gate.hasStarted }
    await waitFor { store.removalSheet?.plan != nil }
    store.toggleRemovalRow(pairDev)
    gate.release()
    await waitFor { gate.hasFinished }
    await waitFor { store.removalSheet?.fingerprint != nil }

    #expect(store.removalSheet?.fingerprint != FirstFingerprintBlockingRemover.staleFingerprint)
    #expect(store.removalSheet?.request.keep == [pairDev])
  }

  @Test
  func aLibraryChangedBetweenOpenAndApplyIsRefusedThenReplanned() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)

    try await openSheet(store, for: "pair-dev")
    try FileManager.default.removeItem(
      at: workspace.projectScopeURL.appendingPathComponent("Sessions/solo-dev.session.json")
    )

    store.applyRemoval()
    await waitFor {
      guard let sheet = store.removalSheet else { return false }
      return sheet.applyErrorMessage != nil && sheet.fingerprint != nil && !sheet.isApplying
    }

    let sheet = try #require(store.removalSheet)
    #expect(sheet.applyErrorMessage == "The library changed since this removal was reviewed. Review it again.")
    // Nothing else uses the persona and directive now, so the re-plan removes them too.
    #expect(sheet.plan?.removals.map(\.node).contains(persona) == true)
    #expect(sheet.plan?.removals.map(\.node).contains(directive) == true)
    #expect(sheet.canApply)
    #expect(FileManager.default.fileExists(atPath: workspace.pairDevSessionURL.path))
  }

  @Test
  func aFailedApplyKeepsTheSheetOpenWithoutReplanning() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let live = WorkspaceRemovalDependencies.live()
    let failingTrash = WorkspaceRemover(
      dependencies: WorkspaceRemovalDependencies(
        readData: live.readData,
        writeData: live.writeData,
        fileExists: live.fileExists,
        moveItem: live.moveItem,
        trashItem: { _ in throw RemovalTestFailure(message: "Trash is full.") }
      )
    )
    let store = try await loadedStore(workspace, remover: failingTrash)

    try await openSheet(store, for: "pair-dev")
    let fingerprint = store.removalSheet?.fingerprint
    store.applyRemoval()
    await waitFor { store.removalSheet?.applyErrorMessage != nil }

    let sheet = try #require(store.removalSheet)
    #expect(sheet.applyErrorMessage == "Removal failed: Trash is full. Nothing was changed.")
    #expect(sheet.fingerprint == fingerprint)
    #expect(!sheet.isApplying)
    #expect(store.removalUndo == nil)
    #expect(FileManager.default.fileExists(atPath: workspace.pairDevSessionURL.path))
  }

  @Test
  func theNextRemovalReplacesTheReceipt() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    try await applyPairDevRemoval(store)
    let first = store.removalUndo?.receipt

    try await openSheet(store, for: "solo-dev")
    store.applyRemoval()
    await waitFor {
      store.removalUndo != nil && store.removalUndo?.receipt != first && store.snapshot.sessions.isEmpty
    }

    #expect(store.removalUndo?.removed.contains(soloDev) == true)
  }

  @Test
  func cancelClosesTheSheetAndAGlobalSessionNeverOpensIt() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)

    try await openSheet(store, for: "pair-dev")
    store.cancelRemoval()
    #expect(store.removalSheet == nil)

    store.presentSessionRemoval([
      WorkspaceSessionListItem(
        id: "pair-dev",
        personaId: "solo-developer",
        directiveId: "small-cli-change",
        fileURL: workspace.pairDevSessionURL,
        sourceScope: .global
      )
    ])
    #expect(store.removalSheet == nil)
  }

  @Test
  func removingBothSessionsRemovesWhatOnlyTheyUseAndUndoRestoresEveryFile() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    let originals = try fileContents(under: workspace.projectScopeURL)
    let kit = ReferenceNode(type: .kit, id: "cli-guardrails")
    let skill = ReferenceNode(type: .skill, id: "contract-boundaries")
    let skillBodyURL = workspace.projectScopeURL.appendingPathComponent("Packs/skills/contract-boundaries.md")
    #expect(originals[skillBodyURL.standardizedFileURL.path] != nil)

    store.presentSessionRemoval(store.snapshot.sessions)
    await waitFor { store.removalSheet?.fingerprint != nil }
    let sheet = try #require(store.removalSheet)
    #expect(sheet.request.roots == [pairDev, soloDev])
    #expect(sheet.title == "Remove 2 sessions")
    #expect(sheet.rows.map(\.node) == [pairDev, soloDev, persona, kit, directive, skill])
    #expect(sheet.rows.allSatisfy { $0.isRemoved })
    #expect(sheet.canApply)

    // The Sessions list drops these from its selection before the reload, so the callback must see the old snapshot.
    var reported: [ReferenceNode]?
    var sessionsWhenReported: [String]?
    store.applyRemoval { removed in
      reported = removed
      sessionsWhenReported = store.snapshot.sessions.map(\.id)
    }
    await waitFor { store.removalUndo != nil && store.snapshot.sessions.isEmpty }

    let removed = try #require(reported)
    #expect(Set(removed) == [pairDev, soloDev, persona, kit, directive, skill])
    #expect(sessionsWhenReported == ["pair-dev", "solo-dev"])
    #expect(SessionsSelectionState.selection(["pair-dev", "solo-dev"], afterRemoving: removed).isEmpty)
    #expect(Set(store.removalUndo?.removed ?? []) == [pairDev, soloDev, persona, kit, directive, skill])
    #expect(store.removalUndo?.receipt.trashed.count == originals.count)
    #expect(try fileContents(under: workspace.projectScopeURL).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: skillBodyURL.path))

    store.undoLastRemoval()
    await waitFor { store.removalUndo == nil && store.snapshot.sessions.count == 2 }

    #expect(try fileContents(under: workspace.projectScopeURL) == originals)
  }

  @Test
  func aSelectionWithAnyGlobalSessionNeverOpensTheSheet() async throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }
    let store = try await loadedStore(workspace)
    let soloDevItem = try #require(store.snapshot.sessions.first { $0.id == "solo-dev" })
    let globalPairDev = WorkspaceSessionListItem(
      id: "pair-dev",
      personaId: "solo-developer",
      directiveId: "small-cli-change",
      fileURL: workspace.pairDevSessionURL,
      sourceScope: .global
    )

    store.presentSessionRemoval([soloDevItem, globalPairDev])
    #expect(store.removalSheet == nil)

    store.presentSessionRemoval([])
    #expect(store.removalSheet == nil)
  }

  // MARK: - Helpers

  private func loadedStore(
    _ workspace: RemovalTestWorkspace,
    remover: (any WorkspaceRemoving)? = nil,
    removalLibraryLoader: (any WorkspaceRemovalLibraryLoading)? = nil
  ) async throws -> WorkspaceStore {
    let store = workspace.makeStore(remover: remover, removalLibraryLoader: removalLibraryLoader)
    store.workspaceURL = workspace.workspaceURL
    store.loadWorkspace()
    await waitFor { store.snapshot.sessions.map(\.id) == ["pair-dev", "solo-dev"] }
    return store
  }

  /// Every regular file under `directory`, by standardized path.
  private func fileContents(under directory: URL) throws -> [String: Data] {
    let urls =
      FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL } ?? []
    var contents: [String: Data] = [:]
    for url in urls where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
      contents[url.standardizedFileURL.path] = try Data(contentsOf: url)
    }
    return contents
  }

  private func pairDevItem(_ store: WorkspaceStore) throws -> WorkspaceSessionListItem {
    try #require(store.snapshot.sessions.first { $0.id == "pair-dev" })
  }

  private func openSheet(_ store: WorkspaceStore, for sessionID: String) async throws {
    let session = try #require(store.snapshot.sessions.first { $0.id == sessionID })
    store.presentSessionRemoval([session])
    await waitFor { store.removalSheet?.fingerprint != nil }
    try #require(store.removalSheet?.canApply == true)
  }

  private func applyPairDevRemoval(_ store: WorkspaceStore) async throws {
    try await openSheet(store, for: "pair-dev")
    store.applyRemoval()
    await waitFor { store.removalUndo != nil && !store.snapshot.sessions.contains { $0.id == "pair-dev" } }
    try #require(store.removalUndo != nil)
  }
}

/// Forwards to `base`, except that the first fingerprint waits for `gate` and then reports a stale value.
private struct FirstFingerprintBlockingRemover: WorkspaceRemoving {
  static let staleFingerprint = "stale"

  let base: any WorkspaceRemoving
  let gate: BlockingCallGate

  func fingerprint(of plan: RemovalPlan, scopes: ScopeSet) throws -> String {
    guard gate.markStarted() == 1 else {
      return try base.fingerprint(of: plan, scopes: scopes)
    }

    gate.waitUntilReleased()
    gate.markFinished()
    return Self.staleFingerprint
  }

  func apply(
    _ request: RemovalRequest,
    reviewedPlan: RemovalPlan,
    library: WorkspaceRemovalLibrary,
    expectedFingerprint: String
  ) throws -> RemovalReceipt {
    try base.apply(request, reviewedPlan: reviewedPlan, library: library, expectedFingerprint: expectedFingerprint)
  }

  func restore(_ receipt: RemovalReceipt) throws {
    try base.restore(receipt)
  }
}
