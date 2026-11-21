import Foundation

/// The PersonaKit scope an entity file lives in.
public enum RemovalScope: String, Sendable, Comparable, CaseIterable {
  case project
  case global

  public static func < (lhs: RemovalScope, rhs: RemovalScope) -> Bool {
    lhs.order < rhs.order
  }

  private var order: Int {
    switch self {
    case .project: return 0
    case .global: return 1
    }
  }
}

/// Where a node's winning definition lives, as the removal planner needs it.
public struct RemovalProvenance: Equatable, Sendable {
  /// Scope that owns the node's winning definition.
  public let scope: RemovalScope
  /// Scope of a same-type, same-id item this node shadows, or `nil` when it shadows nothing.
  public let shadowedScope: RemovalScope?
  /// Root-relative paths of every file the node owns (its JSON, plus a grounding-skill body if any).
  public let paths: [String]

  public init(scope: RemovalScope, shadowedScope: RemovalScope? = nil, paths: [String]) {
    self.scope = scope
    self.shadowedScope = shadowedScope
    self.paths = paths
  }
}

/// What the user asked to remove.
public struct RemovalRequest: Equatable, Sendable {
  /// Items the user picked, any entity type.
  public var roots: Set<ReferenceNode>
  /// Items the user un-picked. A root listed here is kept; a locked-in session listed here is a conflict.
  public var keep: Set<ReferenceNode>
  /// Downstream items the user opted in to removing while cleanup is off.
  public var include: Set<ReferenceNode>
  /// Whether items nothing else will use are removed along with the roots.
  public var cleanup: Bool
  /// List-reference edges the user agreed to remove from a kept item so its target can go.
  public var unlink: Set<ReferenceEdge>

  public init(
    roots: Set<ReferenceNode>,
    keep: Set<ReferenceNode> = [],
    include: Set<ReferenceNode> = [],
    cleanup: Bool = true,
    unlink: Set<ReferenceEdge> = []
  ) {
    self.roots = roots
    self.keep = keep
    self.include = include
    self.cleanup = cleanup
    self.unlink = unlink
  }
}

/// Why a node is removed or retained. Referrer lists are sorted.
public enum RemovalReason: Hashable, Sendable {
  /// The user picked it.
  case selected
  /// A session that names a removed persona or directive root in a required field.
  case requiredByRoot([ReferenceNode])
  /// Every referrer is removed (or unlinked); these are the removed ones.
  case onlyUsedBy([ReferenceNode])
  /// Kept referrers outside the plan still use it.
  case usedBy([ReferenceNode])
  /// Retained because referrers the plan keeps still use it.
  case keptWith([ReferenceNode])
  /// The user kept it.
  case keptByUser
  /// Referrers the plan removes or holds live in another scope, and removal never crosses scopes.
  case otherScope([ReferenceNode])
  /// It would be removable, but cleanup is off and the user didn't include it.
  case cleanupOff
}

/// A node in the plan with the reason it is removed or retained.
public struct RemovalItem: Hashable, Sendable {
  public let node: ReferenceNode
  public let reason: RemovalReason

  public init(node: ReferenceNode, reason: RemovalReason) {
    self.node = node
    self.reason = reason
  }
}

/// Why an unlink edge deserves a closer look before a surface offers it.
public enum RemovalEdgeNote: Hashable, Sendable {
  /// A `forbiddenSkillIds` edge: unlinking drops a stated prohibition, so surfaces leave it unchecked by default.
  case leaveUncheckedByDefault
  /// A `requiresSkillIds` edge: the directive's steps may still name the skill.
  case directiveStepsMayNameSkill
}

/// A list-reference edge removed from a kept item so its target can be removed.
public struct RemovalUnlink: Hashable, Sendable {
  public let edge: ReferenceEdge
  public let note: RemovalEdgeNote?

  public init(edge: ReferenceEdge) {
    self.edge = edge
    switch edge.field {
    case "forbiddenSkillIds": self.note = .leaveUncheckedByDefault
    case "requiresSkillIds": self.note = .directiveStepsMayNameSkill
    default: self.note = nil
    }
  }
}

/// A referrer the plan keeps that still references a removed item.
public struct RemovalBlocker: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// A kept same-scope item lists the removed item; unlinking `clearingUnlinks` clears it.
    case keptReferrer
    /// A referrer in another scope; it is never edited or locked in, so no unlink clears it.
    case otherScopeReferrer
    /// A kept directive's workstream lists the removed session. No unlink clears it; the directive must go or
    /// the session must stay.
    case workstreamReferrer
  }

  /// The removed item that can't go yet.
  public let node: ReferenceNode
  /// The kept item referencing it.
  public let referrer: ReferenceNode
  public let kind: Kind
  /// The edges whose unlinking clears this blocker, sorted. Empty when no unlink can.
  public let clearingUnlinks: [RemovalUnlink]

  public init(node: ReferenceNode, referrer: ReferenceNode, kind: Kind, clearingUnlinks: [RemovalUnlink]) {
    self.node = node
    self.referrer = referrer
    self.kind = kind
    self.clearingUnlinks = clearingUnlinks
  }
}

/// A kept session whose resolved contract would break after the unlinks.
public struct RemovalHardStop: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// Required skills the session gains as unauthorized, sorted.
    case unauthorizedRequiredSkills([String])
    /// The session resolved before the plan and no longer resolves after it.
    case unresolvedContract
  }

  public let session: ReferenceNode
  public let kind: Kind

  public init(session: ReferenceNode, kind: Kind) {
    self.session = session
    self.kind = kind
  }
}

/// A user keep the plan can't honor: a locked-in session.
public struct RemovalConflict: Hashable, Sendable {
  public let session: ReferenceNode
  /// The persona or directive roots that lock the session in, sorted.
  public let requiredBy: [ReferenceNode]

  public init(session: ReferenceNode, requiredBy: [ReferenceNode]) {
    self.session = session
    self.requiredBy = requiredBy
  }
}

/// A kept session whose resolved contract changes because of the plan's unlinks.
public struct RemovalAffectedSession: Hashable, Sendable {
  public let session: ReferenceNode
  /// The unlink edges that change it, sorted.
  public let edges: [ReferenceEdge]

  public init(session: ReferenceNode, edges: [ReferenceEdge]) {
    self.session = session
    self.edges = edges
  }
}

/// Something the user should know that doesn't stop the plan.
public enum RemovalWarning: Hashable, Sendable {
  /// An existing edge already points at a missing id; the planner ignores it.
  case danglingReference(ReferenceEdge)
  /// Removing this node reveals a same-type, same-id item in `scope`.
  case revealsShadowed(ReferenceNode, scope: RemovalScope)
  /// An unlink whose source is itself being removed; the edge goes with it.
  case unlinkSourceRemoved(ReferenceEdge)
  /// A session the unlinks affect that didn't resolve before the plan either, so it wasn't checked.
  case contractNotEvaluated(ReferenceNode)
  /// The plan removes or edits global items, and projects that aren't loaded may use them.
  case unseenProjects
}

/// A request entry the planner refused.
public enum RemovalRejection: Hashable, Sendable {
  case unknownRoot(ReferenceNode)
  case unknownKeep(ReferenceNode)
  case unknownInclude(ReferenceNode)
  /// A node the plan depends on has no provenance; its scope and files are unknown.
  case missingProvenance(ReferenceNode)
  /// The edge isn't in the graph, or points at a missing id.
  case unlinkNotInGraph(ReferenceEdge)
  /// `session.personaId` and `session.directiveId` are never unlinked.
  case unlinkRequiredField(ReferenceEdge)
  /// The edge's source and target live in different scopes; another scope is never edited.
  case unlinkCrossScope(ReferenceEdge)
  /// The edge's target isn't in the plan's removals.
  case unlinkTargetNotRemoved(ReferenceEdge)
}

/// A file the plan depends on, for fingerprinting.
public struct RemovalFileReference: Hashable, Sendable, Comparable {
  public let scope: RemovalScope
  /// Root-relative path.
  public let path: String

  public init(scope: RemovalScope, path: String) {
    self.scope = scope
    self.path = path
  }

  public static func < (lhs: RemovalFileReference, rhs: RemovalFileReference) -> Bool {
    lhs.scope == rhs.scope ? lhs.path < rhs.path : lhs.scope < rhs.scope
  }
}

/// A deterministic removal plan. Every list is sorted: nodes by (type order, id), edges by (from, field, to).
public struct RemovalPlan: Equatable, Sendable {
  public let removals: [RemovalItem]
  public let retained: [RemovalItem]
  public let unlinks: [RemovalUnlink]
  public let blockers: [RemovalBlocker]
  public let hardStops: [RemovalHardStop]
  public let conflicts: [RemovalConflict]
  public let warnings: [RemovalWarning]
  public let rejections: [RemovalRejection]
  public let affectedSessions: [RemovalAffectedSession]
  /// Removed items' files, edited items' files, and every referrer of a removed item.
  public let dependencies: [RemovalFileReference]

  public init(
    removals: [RemovalItem],
    retained: [RemovalItem],
    unlinks: [RemovalUnlink],
    blockers: [RemovalBlocker],
    hardStops: [RemovalHardStop],
    conflicts: [RemovalConflict],
    warnings: [RemovalWarning],
    rejections: [RemovalRejection],
    affectedSessions: [RemovalAffectedSession],
    dependencies: [RemovalFileReference]
  ) {
    self.removals = removals
    self.retained = retained
    self.unlinks = unlinks
    self.blockers = blockers
    self.hardStops = hardStops
    self.conflicts = conflicts
    self.warnings = warnings
    self.rejections = rejections
    self.affectedSessions = affectedSessions
    self.dependencies = dependencies
  }

  /// Whether the plan can be applied as is: no blockers, hard stops, conflicts, or rejected inputs.
  public var isApplicable: Bool {
    blockers.isEmpty && hardStops.isEmpty && conflicts.isEmpty && rejections.isEmpty
  }
}
