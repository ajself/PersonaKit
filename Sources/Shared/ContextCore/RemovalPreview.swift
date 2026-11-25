import Foundation

/// The library as a removal plan leaves it: unlinks applied and removed items gone, except items a blocker still
/// holds and the removed items those reference.
///
/// A blocked item stays, and so does any removed item a held item references, since a kept item that still lists
/// them still resolves them. A literal post-removal state would leave dangling references and the resolver would
/// throw. Pure and deterministic: no file IO.
public struct RemovalPostState: Sendable {
  public let registry: Registry
  /// The input sessions minus gone ones, in input order, each with its `kitOverrides` unlinks applied.
  public let sessions: [SessionFile]

  /// - Parameters:
  ///   - registry: The library before the plan.
  ///   - sessions: The loaded sessions before the plan, with unique ids.
  ///   - removed: Every node the plan removes, held or not.
  ///   - blocked: Removed nodes a blocker still holds.
  ///   - unlinks: The plan's accepted unlink edges.
  public init(
    registry: Registry,
    sessions: [SessionFile],
    removed: Set<ReferenceNode>,
    blocked: Set<ReferenceNode>,
    unlinks: Set<ReferenceEdge>
  ) {
    let incoming = Dictionary(grouping: ReferenceGraph(registry: registry, sessions: sessions).edges, by: \.to)

    // Sorted order is topological (every referrer's type sorts before its target's), so one pass reaches
    // everything a held item references through other removed items.
    var held = blocked
    for node in removed.sorted() where !held.contains(node) {
      if (incoming[node] ?? []).contains(where: { held.contains($0.from) }) {
        held.insert(node)
      }
    }
    let gone = removed.subtracting(held)

    self.registry = Self.postRegistry(registry, removing: gone, unlinking: unlinks)
    self.sessions = sessions.compactMap { session in
      let node = ReferenceNode(type: .session, id: session.id)
      guard !gone.contains(node) else { return nil }
      let unlinkedKits = Set(unlinks.filter { $0.from == node && $0.field == "kitOverrides" }.map(\.to.id))
      return SessionFile(
        id: session.id,
        personaId: session.personaId,
        directiveId: session.directiveId,
        kitOverrides: session.kitOverrides.map { $0.filter { !unlinkedKits.contains($0) } }
      )
    }
  }

  private static func postRegistry(
    _ registry: Registry,
    removing gone: Set<ReferenceNode>,
    unlinking unlinks: Set<ReferenceEdge>
  ) -> Registry {
    func isGone(_ type: ReferenceEntityType, _ id: String) -> Bool {
      gone.contains(ReferenceNode(type: type, id: id))
    }
    func remaining(_ ids: [String], from type: ReferenceEntityType, _ id: String, _ field: String) -> [String] {
      let from = ReferenceNode(type: type, id: id)
      return ids.filter { target in
        !unlinks.contains { $0.from == from && $0.field == field && $0.to.id == target }
      }
    }

    var personas: [String: Persona] = [:]
    for var persona in registry.personas where !isGone(.persona, persona.id) {
      persona.defaultKitIds = remaining(persona.defaultKitIds, from: .persona, persona.id, "defaultKitIds")
      persona.allowedSkillIds = remaining(persona.allowedSkillIds, from: .persona, persona.id, "allowedSkillIds")
      persona.forbiddenSkillIds = remaining(persona.forbiddenSkillIds, from: .persona, persona.id, "forbiddenSkillIds")
      personas[persona.id] = persona
    }

    var kits: [String: Kit] = [:]
    for var kit in registry.kits where !isGone(.kit, kit.id) {
      kit.skillIds = kit.skillIds.map { remaining($0, from: .kit, kit.id, "skillIds") }
      kits[kit.id] = kit
    }

    var directives: [String: Directive] = [:]
    for var directive in registry.directives where !isGone(.directive, directive.id) {
      directive.requiresSkillIds = remaining(
        directive.requiresSkillIds,
        from: .directive,
        directive.id,
        "requiresSkillIds"
      )
      directives[directive.id] = directive
    }

    var skills: [String: Skill] = [:]
    for skill in registry.skills where !isGone(.skill, skill.id) {
      skills[skill.id] = skill
    }

    return Registry(personasById: personas, kitsById: kits, directivesById: directives, skillsById: skills)
  }
}

/// A kept session whose export differs before and after a removal plan.
public struct RemovalPreviewSession: Equatable, Sendable {
  public let sessionId: String
  /// The session's export against the library before the plan.
  public let before: String
  /// The session's export against the plan's post-state.
  public let after: String

  public init(sessionId: String, before: String, after: String) {
    self.sessionId = sessionId
    self.before = before
    self.after = after
  }
}

/// A kept session the preview can't compare, because one of its exports fails.
public struct RemovalUnpreviewableSession: Equatable, Sendable {
  public enum Reason: Equatable, Sendable {
    /// The session doesn't export against the library before the plan; carries the export error's text.
    case noExportBefore(String)
    /// The session exports before the plan but not against its post-state; carries the export error's text.
    case noExportAfter(String)
  }

  public let sessionId: String
  public let reason: Reason

  public init(sessionId: String, reason: Reason) {
    self.sessionId = sessionId
    self.reason = reason
  }
}

/// The contract change a removal plan makes to every session it keeps: each kept session's export before and after.
///
/// It covers every loaded session the plan doesn't remove, in any scope, whatever the plan's applicability, so it
/// also shows changes the plan's affected sessions and hard stops don't cover. Never throws and writes nothing. It
/// passes no trigger input, so the only files it reads are always-on grounding-skill bodies.
public struct RemovalPreview: Equatable, Sendable {
  /// Kept sessions whose export text changes, sorted by session id. Unchanged sessions are omitted.
  public let changed: [RemovalPreviewSession]
  /// Kept sessions with an export that fails, sorted by session id.
  public let unpreviewable: [RemovalUnpreviewableSession]

  public init(changed: [RemovalPreviewSession], unpreviewable: [RemovalUnpreviewableSession]) {
    self.changed = changed
    self.unpreviewable = unpreviewable
  }

  /// Exports each kept session against the library before the plan and against the plan's post-state, with its own
  /// id and `kitOverrides` (the post-state's, after) and no target paths or skill tags.
  ///
  /// - Parameters:
  ///   - plan: The plan to preview, applicable or not.
  ///   - registry: The library the plan was made from.
  ///   - sessions: The loaded sessions the plan was made from. On a duplicate id, the first in input order wins.
  ///   - scopes: Locates grounding-skill bodies.
  ///   - fileManager: Checks that grounding-skill bodies exist; the bodies themselves are read from disk.
  public static func build(
    plan: RemovalPlan,
    registry: Registry,
    sessions: [SessionFile],
    scopes: ScopeSet,
    fileManager: FileManager = .default
  ) -> RemovalPreview {
    var seen: Set<String> = []
    let uniqueSessions = sessions.filter { seen.insert($0.id).inserted }

    let postState = RemovalPostState(
      registry: registry,
      sessions: uniqueSessions,
      removed: Set(plan.removals.map(\.node)),
      blocked: Set(plan.blockers.map(\.node)),
      unlinks: Set(plan.unlinks.map(\.edge))
    )
    let postSessionsById = Dictionary(uniqueKeysWithValues: postState.sessions.map { ($0.id, $0) })
    let removed = Set(plan.removals.map(\.node))

    func export(_ session: SessionFile, from registry: Registry) -> Result<String, Error> {
      Result {
        try SessionExporter.export(
          registry: registry,
          scopes: scopes,
          personaId: session.personaId,
          directiveId: session.directiveId,
          kitOverrides: session.kitOverrides ?? [],
          sessionId: session.id,
          fileManager: fileManager
        )
      }
    }

    var changed: [RemovalPreviewSession] = []
    var unpreviewable: [RemovalUnpreviewableSession] = []

    for session in uniqueSessions.sorted(by: { $0.id < $1.id }) {
      guard !removed.contains(ReferenceNode(type: .session, id: session.id)),
        let postSession = postSessionsById[session.id]
      else { continue }

      let before: String
      switch export(session, from: registry) {
      case .success(let text):
        before = text
      case .failure(let error):
        unpreviewable.append(
          RemovalUnpreviewableSession(sessionId: session.id, reason: .noExportBefore(reasonText(for: error)))
        )
        continue
      }

      switch export(postSession, from: postState.registry) {
      case .success(let after):
        if after != before {
          changed.append(RemovalPreviewSession(sessionId: session.id, before: before, after: after))
        }
      case .failure(let error):
        unpreviewable.append(
          RemovalUnpreviewableSession(sessionId: session.id, reason: .noExportAfter(reasonText(for: error)))
        )
      }
    }

    return RemovalPreview(changed: changed, unpreviewable: unpreviewable)
  }

  /// One line per resolver error (`<source type> <source id> <field> <message> missingId=<id>`, in the error's
  /// sorted order), or a grounding-skill error's message.
  private static func reasonText(for error: Error) -> String {
    switch error {
    case let error as ResolverResolutionError:
      return error.errors.map {
        "\($0.sourceType.rawValue) \($0.sourceId) \($0.field) \($0.message) missingId=\($0.missingId)"
      }
      .joined(separator: "\n")
    case let error as GroundingSkillResolutionError:
      return error.message
    default:
      return error.localizedDescription
    }
  }
}
