import Foundation

/// Plans the removal of PersonaKit entities without breaking the reference graph.
///
/// Pure and deterministic: no file IO, and the same inputs in any order give an equal plan. The planner never
/// throws. Blockers, hard stops, conflicts, warnings, and refused request entries are data in the plan.
///
/// Keeping is always allowed. An item is removed only when every referrer is also removed (or unlinked),
/// so an applicable plan can't leave a dangling reference.
public enum RemovalPlanner {
  public static func plan(
    _ request: RemovalRequest,
    registry: Registry,
    sessions: [SessionFile],
    provenance: [ReferenceNode: RemovalProvenance]
  ) -> RemovalPlan {
    var planning = RemovalPlanning(
      request: request,
      registry: registry,
      sessions: sessions,
      provenance: provenance
    )
    return planning.run()
  }
}

private let requiredFields: Set<String> = ["personaId", "directiveId"]

private struct RemovalPlanning {
  let request: RemovalRequest
  let registry: Registry
  let sessionsById: [String: SessionFile]
  let provenance: [ReferenceNode: RemovalProvenance]

  let nodes: Set<ReferenceNode>
  let edges: Set<ReferenceEdge>
  let incoming: [ReferenceNode: [ReferenceEdge]]
  /// Directives whose workstream lists each loaded session. These links aren't graph edges, so they never
  /// drive the walk; they only block removing the sessions they name.
  let workstreamReferrers: [ReferenceNode: [ReferenceNode]]

  var rejections: Set<RemovalRejection> = []
  var warnings: Set<RemovalWarning> = []
  var removed: [ReferenceNode: RemovalReason] = [:]
  var retained: [ReferenceNode: RemovalReason] = [:]
  var conflicts: [RemovalConflict] = []

  init(
    request: RemovalRequest,
    registry: Registry,
    sessions: [SessionFile],
    provenance: [ReferenceNode: RemovalProvenance]
  ) {
    self.request = request
    self.registry = registry
    self.provenance = provenance

    // A loaded scope set holds one session per id; on a duplicate, the first in input order wins.
    var sessionsById: [String: SessionFile] = [:]
    for session in sessions where sessionsById[session.id] == nil {
      sessionsById[session.id] = session
    }
    self.sessionsById = sessionsById

    let graph = ReferenceGraph(registry: registry, sessions: sessionsById.values.sorted { $0.id < $1.id })
    self.nodes = graph.nodes

    var edges: Set<ReferenceEdge> = []
    var dangling: Set<RemovalWarning> = []
    for edge in graph.edges {
      if graph.nodes.contains(edge.to) {
        edges.insert(edge)
      } else {
        dangling.insert(.danglingReference(edge))
      }
    }
    self.edges = edges
    self.warnings = dangling
    self.incoming = Dictionary(grouping: edges, by: \.to)

    var workstreamReferrers: [ReferenceNode: Set<ReferenceNode>] = [:]
    for directive in registry.directives {
      for sessionId in directive.workstream?.nodes.map(\.sessionId) ?? [] where sessionsById[sessionId] != nil {
        workstreamReferrers[ReferenceNode(type: .session, id: sessionId), default: []]
          .insert(ReferenceNode(type: .directive, id: directive.id))
      }
    }
    self.workstreamReferrers = workstreamReferrers.mapValues { $0.sorted() }
  }

  mutating func run() -> RemovalPlan {
    let roots = known(request.roots, rejecting: RemovalRejection.unknownRoot)
    let keep = known(request.keep, rejecting: RemovalRejection.unknownKeep)
    let include = known(request.include, rejecting: RemovalRejection.unknownInclude)
    let candidateUnlinks = screenUnlinks()

    decideRoots(roots, keep: keep)
    walkDownstream(keep: keep, include: include)

    let unlinks = acceptUnlinks(candidateUnlinks)
    let blockers = findBlockers(unlinks: unlinks)
    let affectedSessions = findAffectedSessions(unlinks: unlinks)
    let hardStops = findHardStops(affectedSessions: affectedSessions, unlinks: unlinks, blockers: blockers)

    rejectMissingProvenance(candidateUnlinks: candidateUnlinks)
    addScopeWarnings(unlinks: unlinks)

    return RemovalPlan(
      removals: removed.map { RemovalItem(node: $0.key, reason: $0.value) }.sorted { $0.node < $1.node },
      retained: retained.map { RemovalItem(node: $0.key, reason: $0.value) }.sorted { $0.node < $1.node },
      unlinks: unlinks.sorted().map(RemovalUnlink.init(edge:)),
      blockers: blockers,
      hardStops: hardStops,
      conflicts: conflicts.sorted { $0.session < $1.session },
      warnings: warnings.sorted { $0.sortKey < $1.sortKey },
      rejections: rejections.sorted { $0.sortKey < $1.sortKey },
      affectedSessions: affectedSessions,
      dependencies: dependencies(unlinks: unlinks)
    )
  }

  // MARK: - Request screening

  private mutating func known(
    _ requested: Set<ReferenceNode>,
    rejecting rejection: (ReferenceNode) -> RemovalRejection
  ) -> Set<ReferenceNode> {
    for node in requested where !nodes.contains(node) {
      rejections.insert(rejection(node))
    }
    return requested.intersection(nodes)
  }

  /// Unlinks that are list references in the graph within one scope. Whether the target is removed is
  /// checked after the walk.
  private mutating func screenUnlinks() -> Set<ReferenceEdge> {
    var candidates: Set<ReferenceEdge> = []
    for edge in request.unlink {
      if !edges.contains(edge) {
        rejections.insert(.unlinkNotInGraph(edge))
      } else if requiredFields.contains(edge.field) {
        rejections.insert(.unlinkRequiredField(edge))
      } else if !sameScope(edge.from, edge.to) {
        rejections.insert(.unlinkCrossScope(edge))
      } else {
        candidates.insert(edge)
      }
    }
    return candidates
  }

  // MARK: - Roots and locked-in sessions

  /// Decides roots, then locks in sessions that name a removed persona or directive root in a required
  /// field. This runs before the downstream walk because it goes against the topological order.
  private mutating func decideRoots(_ roots: Set<ReferenceNode>, keep: Set<ReferenceNode>) {
    for root in roots {
      if keep.contains(root) {
        retained[root] = .keptByUser
      } else {
        removed[root] = .selected
      }
    }

    var lockedBy: [ReferenceNode: [ReferenceNode]] = [:]
    for root in removed.keys where root.type == .persona || root.type == .directive {
      for edge in incoming[root] ?? [] where requiredFields.contains(edge.field) && sameScope(edge.from, root) {
        lockedBy[edge.from, default: []].append(root)
      }
    }

    for (session, requiredBy) in lockedBy {
      let requiredBy = requiredBy.sorted()
      if keep.contains(session) {
        conflicts.append(RemovalConflict(session: session, requiredBy: requiredBy))
        retained[session] = nil
      }
      if removed[session] != .selected {
        removed[session] = .requiredByRoot(requiredBy)
      }
    }
  }

  // MARK: - Downstream walk

  /// Walks everything downstream of the removed set in `ReferenceEntityType` order (topological: every
  /// referrer's type sorts before its target's). The walk continues through items the user's choices decide
  /// (removed, kept by the user, kept with those, or held by cleanup being off) and stops at items something
  /// outside the plan uses or that live in another scope.
  ///
  /// Unlinks don't change the walk. A downstream item with a kept referrer is retained, never a blocker, so
  /// an unlink only clears a blocker on a root; one aimed at a retained item is rejected afterward.
  private mutating func walkDownstream(keep: Set<ReferenceNode>, include: Set<ReferenceNode>) {
    var walkedThrough = Set(removed.keys)
    for (node, reason) in retained where Self.continuesWalk(reason) {
      walkedThrough.insert(node)
    }

    let edgesByFrom = Dictionary(grouping: edges, by: \.from)

    for type in ReferenceEntityType.allCases.sorted() {
      let reached = Set(
        walkedThrough.flatMap { edgesByFrom[$0] ?? [] }
          .map(\.to)
          .filter { $0.type == type && removed[$0] == nil && retained[$0] == nil }
      )

      for node in reached.sorted() {
        let referrers = (incoming[node] ?? []).map(\.from)
        let removedReferrers = Set(referrers.filter { removed[$0] != nil })
        let keptReferrers = Set(referrers.filter { removed[$0] == nil })
        let outsideReferrers = keptReferrers.filter { !walkedThrough.contains($0) }
        let otherScopeReferrers = Set(referrers.filter { walkedThrough.contains($0) && !sameScope($0, node) })

        let reason: RemovalReason
        if keep.contains(node) {
          reason = .keptByUser
        } else if !otherScopeReferrers.isEmpty {
          reason = .otherScope(otherScopeReferrers.sorted())
        } else if !outsideReferrers.isEmpty {
          reason = .usedBy(outsideReferrers.sorted())
        } else if !keptReferrers.isEmpty {
          reason = .keptWith(keptReferrers.sorted())
        } else if request.cleanup || include.contains(node) {
          removed[node] = .onlyUsedBy(removedReferrers.sorted())
          walkedThrough.insert(node)
          continue
        } else {
          reason = .cleanupOff
        }

        retained[node] = reason
        if otherScopeReferrers.isEmpty && Self.continuesWalk(reason) {
          walkedThrough.insert(node)
        }
      }
    }
  }

  private static func continuesWalk(_ reason: RemovalReason) -> Bool {
    switch reason {
    case .keptByUser, .keptWith, .cleanupOff: return true
    default: return false
    }
  }

  // MARK: - Unlinks, blockers, affected sessions

  private mutating func acceptUnlinks(_ candidates: Set<ReferenceEdge>) -> Set<ReferenceEdge> {
    var accepted: Set<ReferenceEdge> = []
    for edge in candidates {
      if removed[edge.from] != nil {
        warnings.insert(.unlinkSourceRemoved(edge))
      } else if removed[edge.to] == nil {
        rejections.insert(.unlinkTargetNotRemoved(edge))
      } else {
        accepted.insert(edge)
      }
    }
    return accepted
  }

  private func findBlockers(unlinks: Set<ReferenceEdge>) -> [RemovalBlocker] {
    var blocking: [ReferenceNode: [ReferenceNode: [ReferenceEdge]]] = [:]
    for node in removed.keys {
      for edge in incoming[node] ?? [] where removed[edge.from] == nil && !unlinks.contains(edge) {
        blocking[node, default: [:]][edge.from, default: []].append(edge)
      }
    }

    var blockers: [RemovalBlocker] = []
    for (node, byReferrer) in blocking {
      for (referrer, edges) in byReferrer {
        if sameScope(referrer, node) {
          let clearing = edges.filter { !requiredFields.contains($0.field) }.sorted()
          blockers.append(
            RemovalBlocker(
              node: node,
              referrer: referrer,
              kind: .keptReferrer,
              clearingUnlinks: clearing.map(RemovalUnlink.init(edge:))
            )
          )
        } else if !resolvesToShadowed(node, from: referrer) {
          blockers.append(
            RemovalBlocker(node: node, referrer: referrer, kind: .otherScopeReferrer, clearingUnlinks: [])
          )
        }
      }
    }

    for (session, directives) in workstreamReferrers where removed[session] != nil {
      for directive in directives where removed[directive] == nil {
        if sameScope(directive, session) || !resolvesToShadowed(session, from: directive) {
          blockers.append(
            RemovalBlocker(node: session, referrer: directive, kind: .workstreamReferrer, clearingUnlinks: [])
          )
        }
      }
    }
    return blockers.sorted { ($0.node, $0.referrer) < ($1.node, $1.referrer) }
  }

  /// Kept sessions whose resolved contract changes because of an unlink.
  private func findAffectedSessions(unlinks: Set<ReferenceEdge>) -> [RemovalAffectedSession] {
    let keptSessions = sessionsById.values.filter { removed[ReferenceNode(type: .session, id: $0.id)] == nil }
    var edgesBySession: [String: [ReferenceEdge]] = [:]

    for edge in unlinks {
      let id = edge.from.id
      let touched: [SessionFile]
      switch edge.from.type {
      case .session:
        touched = keptSessions.filter { $0.id == id }
      case .persona:
        touched = keptSessions.filter { $0.personaId == id }
      case .directive:
        touched = keptSessions.filter { $0.directiveId == id }
      case .kit:
        touched = keptSessions.filter { resolvedKitIds(of: $0).contains(id) }
      case .skill:
        touched = []
      }
      for session in touched {
        edgesBySession[session.id, default: []].append(edge)
      }
    }

    return edgesBySession.sorted { $0.key < $1.key }.map {
      RemovalAffectedSession(session: ReferenceNode(type: .session, id: $0.key), edges: $0.value.sorted())
    }
  }

  private func resolvedKitIds(of session: SessionFile) -> Set<String> {
    Set((registry.personasById[session.personaId]?.defaultKitIds ?? []) + (session.kitOverrides ?? []))
  }

  // MARK: - Hard stop

  /// Resolves each affected session before and after the plan with the contract resolver's own skill routing
  /// and authorization, and stops on any required skill it gains as unauthorized.
  ///
  /// The post-state applies the unlinks and the removals, except items a blocker still holds and whatever the
  /// walk removed only through them: those can't go, so a kept item that still lists them still resolves them.
  private mutating func findHardStops(
    affectedSessions: [RemovalAffectedSession],
    unlinks: Set<ReferenceEdge>,
    blockers: [RemovalBlocker]
  ) -> [RemovalHardStop] {
    guard !affectedSessions.isEmpty else { return [] }

    // A blocked item stays, and so does everything the walk removed only through it.
    var held = Set(blockers.map(\.node))
    for node in removed.keys.sorted() where !held.contains(node) {
      if (incoming[node] ?? []).contains(where: { held.contains($0.from) && !unlinks.contains($0) }) {
        held.insert(node)
      }
    }
    let gone = Set(removed.keys).subtracting(held)
    let postRegistry = Self.postRegistry(registry, removing: gone, unlinking: unlinks)
    let scopes = ScopeSet(projectScopeURL: nil, globalScopeURL: nil)

    var hardStops: [RemovalHardStop] = []
    for affected in affectedSessions {
      guard let session = sessionsById[affected.session.id] else { continue }
      let unlinkedKits = Set(
        unlinks.filter { $0.from == affected.session && $0.field == "kitOverrides" }.map(\.to.id)
      )
      let postOverrides = session.kitOverrides.map { $0.filter { !unlinkedKits.contains($0) } }

      let before = try? SessionContractResolver.resolve(
        definition: SessionContractDefinition(
          personaId: session.personaId,
          directiveId: session.directiveId,
          kitOverrides: session.kitOverrides
        ),
        sessionId: session.id,
        registry: registry,
        scopes: scopes
      )
      let after = try? SessionContractResolver.resolve(
        definition: SessionContractDefinition(
          personaId: session.personaId,
          directiveId: session.directiveId,
          kitOverrides: postOverrides
        ),
        sessionId: session.id,
        registry: postRegistry,
        scopes: scopes
      )

      switch (before, after) {
      case (nil, _):
        warnings.insert(.contractNotEvaluated(affected.session))
      case (.some, nil):
        hardStops.append(RemovalHardStop(session: affected.session, kind: .unresolvedContract))
      case (.some(let before), .some(let after)):
        let gained = Set(after.skillAuthorization.unauthorizedRequiredSkillIds)
          .subtracting(before.skillAuthorization.unauthorizedRequiredSkillIds)
        if !gained.isEmpty {
          hardStops.append(
            RemovalHardStop(session: affected.session, kind: .unauthorizedRequiredSkills(gained.sorted()))
          )
        }
      }
    }
    return hardStops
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
    for persona in registry.personas where !isGone(.persona, persona.id) {
      personas[persona.id] = Persona(
        id: persona.id,
        version: persona.version,
        name: persona.name,
        summary: persona.summary,
        responsibilities: persona.responsibilities,
        values: persona.values,
        nonGoals: persona.nonGoals,
        environment: persona.environment,
        defaultKitIds: remaining(persona.defaultKitIds, from: .persona, persona.id, "defaultKitIds"),
        allowedSkillIds: remaining(persona.allowedSkillIds, from: .persona, persona.id, "allowedSkillIds"),
        forbiddenSkillIds: remaining(persona.forbiddenSkillIds, from: .persona, persona.id, "forbiddenSkillIds"),
        forbiddenCapabilities: persona.forbiddenCapabilities
      )
    }

    var kits: [String: Kit] = [:]
    for kit in registry.kits where !isGone(.kit, kit.id) {
      kits[kit.id] = Kit(
        id: kit.id,
        version: kit.version,
        name: kit.name,
        summary: kit.summary,
        skillIds: kit.skillIds.map { remaining($0, from: .kit, kit.id, "skillIds") }
      )
    }

    var directives: [String: Directive] = [:]
    for directive in registry.directives where !isGone(.directive, directive.id) {
      directives[directive.id] = Directive(
        id: directive.id,
        version: directive.version,
        title: directive.title,
        goal: directive.goal,
        steps: directive.steps,
        acceptanceCriteria: directive.acceptanceCriteria,
        verification: directive.verification,
        requiresSkillIds: remaining(directive.requiresSkillIds, from: .directive, directive.id, "requiresSkillIds"),
        workstream: directive.workstream,
        parameters: directive.parameters,
        risk: directive.risk
      )
    }

    var skills: [String: Skill] = [:]
    for skill in registry.skills where !isGone(.skill, skill.id) {
      skills[skill.id] = skill
    }

    return Registry(personasById: personas, kitsById: kits, directivesById: directives, skillsById: skills)
  }

  // MARK: - Provenance, scope, warnings, dependencies

  private func scope(of node: ReferenceNode) -> RemovalScope? {
    provenance[node]?.scope
  }

  /// Two nodes share a scope only when both have provenance and it matches. Unknown scope is never shared.
  private func sameScope(_ lhs: ReferenceNode, _ rhs: ReferenceNode) -> Bool {
    guard let lhsScope = scope(of: lhs), let rhsScope = scope(of: rhs) else { return false }
    return lhsScope == rhsScope
  }

  /// Whether `referrer`, in another scope, will resolve to the same-type, same-id item `node` shadows.
  private func resolvesToShadowed(_ node: ReferenceNode, from referrer: ReferenceNode) -> Bool {
    guard let shadowed = provenance[node]?.shadowedScope, let referrerScope = scope(of: referrer) else {
      return false
    }
    return shadowed == .global || shadowed == referrerScope
  }

  private func referrersOfRemoved() -> Set<ReferenceNode> {
    Set(removed.keys.flatMap { (incoming[$0] ?? []).map(\.from) + (workstreamReferrers[$0] ?? []) })
  }

  private mutating func rejectMissingProvenance(candidateUnlinks: Set<ReferenceEdge>) {
    var relevant = Set(removed.keys).union(retained.keys).union(referrersOfRemoved())
    for edge in candidateUnlinks {
      relevant.insert(edge.from)
      relevant.insert(edge.to)
    }
    for node in relevant where provenance[node] == nil {
      rejections.insert(.missingProvenance(node))
    }
  }

  private mutating func addScopeWarnings(unlinks: Set<ReferenceEdge>) {
    var touchesGlobal = false
    for node in removed.keys {
      guard let provenance = provenance[node] else { continue }
      if let shadowed = provenance.shadowedScope {
        warnings.insert(.revealsShadowed(node, scope: shadowed))
      }
      if provenance.scope == .global { touchesGlobal = true }
    }
    if unlinks.contains(where: { scope(of: $0.from) == .global }) {
      touchesGlobal = true
    }
    if touchesGlobal {
      warnings.insert(.unseenProjects)
    }
  }

  private func dependencies(unlinks: Set<ReferenceEdge>) -> [RemovalFileReference] {
    let nodes = Set(removed.keys).union(unlinks.map(\.from)).union(referrersOfRemoved())
    var files: Set<RemovalFileReference> = []
    for node in nodes {
      guard let provenance = provenance[node] else { continue }
      for path in provenance.paths {
        files.insert(RemovalFileReference(scope: provenance.scope, path: path))
      }
    }
    return files.sorted()
  }
}

// MARK: - Sorting

extension RemovalWarning {
  fileprivate var sortKey: RemovalSortKey {
    switch self {
    case .danglingReference(let edge): return RemovalSortKey(rank: 0, edge: edge)
    case .revealsShadowed(let node, _): return RemovalSortKey(rank: 1, node: node)
    case .unlinkSourceRemoved(let edge): return RemovalSortKey(rank: 2, edge: edge)
    case .contractNotEvaluated(let node): return RemovalSortKey(rank: 3, node: node)
    case .unseenProjects: return RemovalSortKey(rank: 4)
    }
  }
}

extension RemovalRejection {
  fileprivate var sortKey: RemovalSortKey {
    switch self {
    case .unknownRoot(let node): return RemovalSortKey(rank: 0, node: node)
    case .unknownKeep(let node): return RemovalSortKey(rank: 1, node: node)
    case .unknownInclude(let node): return RemovalSortKey(rank: 2, node: node)
    case .missingProvenance(let node): return RemovalSortKey(rank: 3, node: node)
    case .unlinkNotInGraph(let edge): return RemovalSortKey(rank: 4, edge: edge)
    case .unlinkRequiredField(let edge): return RemovalSortKey(rank: 5, edge: edge)
    case .unlinkCrossScope(let edge): return RemovalSortKey(rank: 6, edge: edge)
    case .unlinkTargetNotRemoved(let edge): return RemovalSortKey(rank: 7, edge: edge)
    }
  }
}

/// Orders enum cases by declaration rank, then by the node or edge they carry.
private struct RemovalSortKey: Comparable {
  let rank: Int
  var node: ReferenceNode?
  var edge: ReferenceEdge?

  init(rank: Int, node: ReferenceNode? = nil, edge: ReferenceEdge? = nil) {
    self.rank = rank
    self.node = node
    self.edge = edge
  }

  static func < (lhs: RemovalSortKey, rhs: RemovalSortKey) -> Bool {
    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
    if let lhsNode = lhs.node, let rhsNode = rhs.node, lhsNode != rhsNode { return lhsNode < rhsNode }
    if let lhsEdge = lhs.edge, let rhsEdge = rhs.edge { return lhsEdge < rhsEdge }
    return false
  }
}
