import ContextCore
import ContextWorkspaceCore
import Foundation
import StudioFoundation

@testable import StudioFeatures

/// A temp-dir copy of `Fixtures/studio-demo-workspace` with a second session, `pair-dev`, that uses the same
/// persona and directive as `solo-dev`, plus an empty trash directory for the injected remover.
struct RemovalTestWorkspace {
  let rootURL: URL
  let workspaceURL: URL
  let trashURL: URL

  var projectScopeURL: URL {
    workspaceURL.appendingPathComponent(".personakit")
  }

  var pairDevSessionURL: URL {
    projectScopeURL.appendingPathComponent("Sessions/pair-dev.session.json")
  }

  static let pairDevJSON = Data(
    """
    {
      "id": "pair-dev",
      "personaId": "solo-developer",
      "directiveId": "small-cli-change"
    }

    """.utf8
  )

  init() throws {
    let fileManager = FileManager.default
    rootURL = fileManager.temporaryDirectory
      .appendingPathComponent("RemovalTestWorkspace-\(UUID().uuidString)", isDirectory: true)
    workspaceURL = rootURL.appendingPathComponent("Workspace", isDirectory: true)
    trashURL = rootURL.appendingPathComponent("Trash", isDirectory: true)

    try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try fileManager.copyItem(
      at: fixturesRootURL().appendingPathComponent("studio-demo-workspace", isDirectory: true),
      to: workspaceURL
    )
    try fileManager.createDirectory(at: trashURL, withIntermediateDirectories: true)
    try Self.pairDevJSON.write(to: pairDevSessionURL)
  }

  func remove() {
    try? FileManager.default.removeItem(at: rootURL)
  }

  /// Live filesystem removal whose Trash is `trashURL`, never the real one.
  var remover: WorkspaceRemover {
    let live = WorkspaceRemovalDependencies.live()
    let trashURL = trashURL
    return WorkspaceRemover(
      dependencies: WorkspaceRemovalDependencies(
        readData: live.readData,
        writeData: live.writeData,
        fileExists: live.fileExists,
        moveItem: live.moveItem,
        trashItem: { url in
          let destination = trashURL.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
          try FileManager.default.moveItem(at: url, to: destination)
          return destination
        }
      )
    )
  }

  /// A store reading only this workspace: no global scope, and every builder a reload touches is injected.
  @MainActor
  func makeStore(
    remover: (any WorkspaceRemoving)? = nil,
    removalLibraryLoader: (any WorkspaceRemovalLibraryLoading)? = nil
  ) -> WorkspaceStore {
    let noGlobalScope: @Sendable () -> URL? = { nil }
    return WorkspaceStore(
      snapshotBuilder: WorkspaceSnapshotBuilder(globalScopeProvider: noGlobalScope),
      workspaceValidator: WorkspaceStoreStubWorkspaceValidator { _ in
        WorkspaceValidationSnapshot(summary: "ok", issues: [])
      },
      sessionMapBuilder: WorkspaceSessionMapBuilder(globalScopeProvider: noGlobalScope),
      workspaceRelationshipMapBuilder: WorkspaceRelationshipMapBuilder(globalScopeProvider: noGlobalScope),
      globalScopeProvider: WorkspaceGlobalScopeProvider(initialURL: nil, fallback: noGlobalScope),
      remover: remover ?? self.remover,
      removalLibraryLoader: removalLibraryLoader,
      fileEventSource: nil,
      liveReloadClock: ContinuousClock()
    )
  }
}

struct RemovalTestFailure: LocalizedError {
  let message: String

  var errorDescription: String? {
    message
  }
}

struct StubRemovalLibraryLoader: WorkspaceRemovalLibraryLoading {
  let loadHandler: @Sendable (URL) throws -> WorkspaceRemovalLibrary

  func load(workspaceURL: URL) throws -> WorkspaceRemovalLibrary {
    try loadHandler(workspaceURL)
  }
}

/// Forwards to `base`, except that fingerprinting throws.
struct FingerprintFailingRemover: WorkspaceRemoving {
  let base: any WorkspaceRemoving

  func fingerprint(of plan: RemovalPlan, scopes: ScopeSet) throws -> String {
    throw RemovalTestFailure(message: "Fingerprint failed.")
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
