import ContextCore
import ContextWorkspaceCore
import Foundation

/// Loads the library a removal is planned and applied against.
package protocol WorkspaceRemovalLibraryLoading: Sendable {
  /// Reads the registry, sessions, and provenance for `workspaceURL` from one resolved scope set.
  func load(workspaceURL: URL) throws -> WorkspaceRemovalLibrary
}

/// Filesystem-backed removal library loader.
///
/// Resolves one `ScopeSet` (the workspace's project scope plus the current global scope) and reads the registry,
/// the sessions, and the snapshot behind provenance from that same set, so a plan never mixes scopes from two
/// reads.
package struct WorkspaceRemovalLibraryLoader: WorkspaceRemovalLibraryLoading {
  private let globalScopeProvider: WorkspaceGlobalScopeProvider

  package init(globalScopeProvider: WorkspaceGlobalScopeProvider) {
    self.globalScopeProvider = globalScopeProvider
  }

  /// Reads the global scope the way a store without a provider does: `~/.personakit` when it exists.
  package init() {
    self.init(
      globalScopeProvider: WorkspaceGlobalScopeProvider(
        initialURL: nil,
        fallback: { WorkspaceScopeResolver.defaultGlobalScopeURL() }
      )
    )
  }

  package func load(workspaceURL: URL) throws -> WorkspaceRemovalLibrary {
    let projectScopeURL = try WorkspaceProjectScopeResolver.resolveProjectScopeURL(
      workspaceURL,
      directoryExists: { WorkspaceScopeResolver.directoryExists($0) },
      fileExists: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    )
    let scopes = ScopeSet(
      projectScopeURL: projectScopeURL,
      globalScopeURL: globalScopeProvider.current()
    )

    let registry = try Registry.load(scopes: scopes)
    let sessions = try SessionFileLoader.list(scopes: scopes)
    // `build(scopes:)` reads only the scopes it is given; the provider is never consulted.
    let snapshot = try WorkspaceSnapshotBuilder(globalScopeProvider: { scopes.globalScopeURL })
      .build(scopes: scopes)
    let provenance = WorkspaceRemovalProvenance.build(
      snapshot: snapshot,
      scopes: scopes,
      fileExists: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    )

    return WorkspaceRemovalLibrary(
      registry: registry,
      sessions: sessions,
      provenance: provenance,
      scopes: scopes
    )
  }
}
