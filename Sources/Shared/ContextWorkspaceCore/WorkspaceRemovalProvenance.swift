import ContextCore
import Foundation

/// Builds the removal planner's provenance map from a workspace snapshot.
///
/// Each winning item maps to its scope, the scope of the item it shadows, and its files relative to its own scope
/// root: its JSON, plus `Packs/skills/<id>.md` for a skill when that body exists in the same scope. An item whose
/// file can't be placed under its scope's root is left out, so the planner rejects any plan that depends on it.
public enum WorkspaceRemovalProvenance {
  public static func build(
    snapshot: WorkspaceSnapshot,
    scopes: ScopeSet,
    fileExists: (URL) -> Bool
  ) -> [ReferenceNode: RemovalProvenance] {
    var result: [ReferenceNode: RemovalProvenance] = [:]

    func add(
      _ type: ReferenceEntityType,
      id: String,
      fileURL: URL,
      sourceScope: WorkspaceSourceScope,
      shadowedFileURL: URL?,
      shadowedScope: WorkspaceSourceScope?
    ) {
      let scope = removalScope(sourceScope)
      guard let root = rootURL(for: scope, scopes: scopes),
        let path = relativePath(of: fileURL, in: root)
      else {
        return
      }

      var paths = [path]
      if type == .skill {
        let bodyPath = GroundingSkillSupport.groundingSkillBodyRelativePath(id: id)
        if fileExists(root.appendingPathComponent(bodyPath)) {
          paths.append(bodyPath)
        }
      }

      let shadowed = shadowedFileURL.flatMap { url in
        scopeContaining(url, scopes: scopes) ?? shadowedScope.map(removalScope)
      }
      result[ReferenceNode(type: type, id: id)] = RemovalProvenance(
        scope: scope,
        shadowedScope: shadowed,
        paths: paths
      )
    }

    for item in snapshot.sessions {
      add(
        .session,
        id: item.id,
        fileURL: item.fileURL,
        sourceScope: item.sourceScope,
        shadowedFileURL: item.shadowedFileURL,
        shadowedScope: item.shadowedScope
      )
    }

    let entityItems: [(ReferenceEntityType, [WorkspaceListItem])] = [
      (.persona, snapshot.personas),
      (.kit, snapshot.kits),
      (.directive, snapshot.directives),
      (.skill, snapshot.skills),
    ]
    for (type, items) in entityItems {
      for item in items {
        add(
          type,
          id: item.id,
          fileURL: item.fileURL,
          sourceScope: item.sourceScope,
          shadowedFileURL: item.shadowedFileURL,
          shadowedScope: item.shadowedScope
        )
      }
    }

    return result
  }

  static func rootURL(for scope: RemovalScope, scopes: ScopeSet) -> URL? {
    switch scope {
    case .project: return scopes.projectScopeURL
    case .global: return scopes.globalScopeURL
    }
  }

  private static func removalScope(_ scope: WorkspaceSourceScope) -> RemovalScope {
    switch scope {
    case .project: return .project
    case .global: return .global
    }
  }

  private static func scopeContaining(_ fileURL: URL, scopes: ScopeSet) -> RemovalScope? {
    RemovalScope.allCases.first { scope in
      rootURL(for: scope, scopes: scopes).flatMap { relativePath(of: fileURL, in: $0) } != nil
    }
  }

  /// Matches `ListJSONCommand`: compare standardized URLs first, then symlink-resolved ones.
  private static func relativePath(of fileURL: URL, in root: URL) -> String? {
    let candidates: [(URL, URL)] = [
      (fileURL.standardizedFileURL, root.standardizedFileURL),
      (fileURL.resolvingSymlinksInPath(), root.resolvingSymlinksInPath()),
    ]

    for (file, base) in candidates {
      let baseComponents = base.pathComponents
      let fileComponents = file.pathComponents

      if fileComponents.count > baseComponents.count, fileComponents.starts(with: baseComponents) {
        return fileComponents.dropFirst(baseComponents.count).joined(separator: "/")
      }
    }

    return nil
  }
}
