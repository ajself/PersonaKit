import ContextCore
import ContextWorkspaceCore
import Foundation

/// One row of the removal sheet: a plan item, its checkbox, and why it is there.
struct WorkspaceRemovalRow: Equatable, Identifiable {
  let node: ReferenceNode
  let reason: RemovalReason
  /// Checked: the item is in the plan's removals.
  let isRemoved: Bool

  var id: ReferenceNode {
    node
  }

  var title: String {
    WorkspaceRemovalText.describe(node)
  }

  /// Locked rows show their state but can't be toggled: the plan, not the user, decides them.
  var isLocked: Bool {
    switch reason {
    case .requiredByRoot, .usedBy, .keptWith, .otherScope:
      return true
    case .selected, .keptByUser, .onlyUsedBy, .cleanupOff:
      return false
    }
  }

  var reasonText: String {
    WorkspaceRemovalText.reason(reason)
  }
}

/// The removal sheet as the user reviews it: the request, the plan it gives, and the gate on Apply.
struct WorkspaceRemovalSheetState: Equatable, Identifiable {
  let workspaceURL: URL
  var request: RemovalRequest
  /// `nil` until the library loads, or when it fails to.
  var plan: RemovalPlan?
  /// The fingerprint of `plan`'s files, `nil` until computed or when computing it failed.
  var fingerprint: String?
  var isLoading = true
  var isApplying = false
  /// A loader or fingerprint failure. Apply stays disabled while one is shown.
  var errorMessage: String?
  /// Why the last Apply was refused or failed.
  var applyErrorMessage: String?

  init(workspaceURL: URL, request: RemovalRequest) {
    self.workspaceURL = workspaceURL
    self.request = request
  }

  var id: String {
    ([workspaceURL.path(percentEncoded: false)] + request.roots.sorted().map(WorkspaceRemovalText.describe))
      .joined(separator: "::")
  }

  var title: String {
    let roots = request.roots.sorted()
    if roots.count == 1, let root = roots.first {
      return "Remove \(root.type.rawValue) “\(root.id)”"
    }
    if roots.allSatisfy({ $0.type == .session }) {
      return "Remove \(roots.count) sessions"
    }
    return "Remove \(roots.count) items"
  }

  var rows: [WorkspaceRemovalRow] {
    guard let plan else {
      return []
    }
    return Self.rows(for: plan)
  }

  var canEdit: Bool {
    plan != nil && !isApplying
  }

  var canApply: Bool {
    guard let plan, !isApplying, !isLoading else {
      return false
    }
    return plan.isApplicable && !plan.removals.isEmpty && fingerprint != nil
  }

  var applyTitle: String {
    switch plan?.removals.count ?? 0 {
    case 0: return "Move to Trash"
    case 1: return "Move 1 Item to Trash"
    case let count: return "Move \(count) Items to Trash"
    }
  }

  /// Removals and retained items in one list, sorted by (type order, id).
  static func rows(for plan: RemovalPlan) -> [WorkspaceRemovalRow] {
    let removed = plan.removals.map { WorkspaceRemovalRow(node: $0.node, reason: $0.reason, isRemoved: true) }
    let retained = plan.retained.map { WorkspaceRemovalRow(node: $0.node, reason: $0.reason, isRemoved: false) }
    return (removed + retained).sorted { $0.node < $1.node }
  }

  /// The request after the user flips `row`'s checkbox, or `nil` for a locked row.
  static func request(_ request: RemovalRequest, toggling row: WorkspaceRemovalRow) -> RemovalRequest? {
    var request = request
    switch row.reason {
    case .selected:
      request.keep.insert(row.node)
    case .keptByUser:
      request.keep.remove(row.node)
      // A keep made while cleanup was on: with cleanup off, dropping it alone would leave the item unchecked.
      if !request.cleanup, !request.roots.contains(row.node) {
        request.include.insert(row.node)
      }
    case .onlyUsedBy:
      // An include made while cleanup was off: with cleanup on, dropping it alone would leave the item checked.
      request.include.remove(row.node)
      if request.cleanup {
        request.keep.insert(row.node)
      }
    case .cleanupOff:
      request.include.insert(row.node)
    case .requiredByRoot, .usedBy, .keptWith, .otherScope:
      return nil
    }
    return request
  }
}

/// What the Undo banner offers after a removal applies. In memory only.
struct WorkspaceRemovalUndoState: Equatable {
  let receipt: RemovalReceipt
  let removed: [ReferenceNode]
  var isRestoring = false
  var errorMessage: String?

  init(receipt: RemovalReceipt, removed: [ReferenceNode]) {
    self.receipt = receipt
    self.removed = removed
  }

  var message: String {
    if removed.count == 1, let node = removed.first {
      return "Moved \(WorkspaceRemovalText.describe(node)) to the Trash."
    }
    return "Moved \(removed.count) items to the Trash."
  }
}

/// User-facing text for removal plans.
enum WorkspaceRemovalText {
  static func describe(_ node: ReferenceNode) -> String {
    "\(node.type.rawValue) \(node.id)"
  }

  /// Up to three nodes, then a count of the rest.
  static func list(_ nodes: [ReferenceNode]) -> String {
    let shown = nodes.prefix(3).map(describe)
    let rest = nodes.count - shown.count
    return rest > 0 ? shown.joined(separator: ", ") + " and \(rest) more" : shown.joined(separator: ", ")
  }

  static func reason(_ reason: RemovalReason) -> String {
    switch reason {
    case .selected:
      return "Selected"
    case .requiredByRoot(let roots):
      return "Required by \(list(roots))"
    case .onlyUsedBy(let referrers):
      return "Only used by \(list(referrers))"
    case .usedBy(let referrers):
      return "Used by \(list(referrers))"
    case .keptWith(let referrers):
      return "Kept with \(list(referrers))"
    case .keptByUser:
      return "Kept"
    case .otherScope(let referrers):
      return "In a different scope from \(list(referrers))"
    case .cleanupOff:
      return "Nothing else will use it"
    }
  }

  static func blocker(_ blocker: RemovalBlocker) -> String {
    let node = describe(blocker.node)
    let referrer = describe(blocker.referrer)
    switch blocker.kind {
    case .keptReferrer:
      return "\(referrer) still lists \(node) and is kept."
    case .otherScopeReferrer:
      return "\(referrer), in another scope, still uses \(node)."
    case .workstreamReferrer:
      return "\(referrer)'s workstream lists \(node)."
    }
  }

  static func hardStop(_ hardStop: RemovalHardStop) -> String {
    let session = describe(hardStop.session)
    switch hardStop.kind {
    case .unauthorizedRequiredSkills(let ids):
      return "\(session) would require skills it isn't allowed: \(ids.joined(separator: ", "))."
    case .unresolvedContract:
      return "\(session) would no longer resolve."
    }
  }

  static func conflict(_ conflict: RemovalConflict) -> String {
    "\(describe(conflict.session)) can't be kept: \(list(conflict.requiredBy)) requires it."
  }

  static func warning(_ warning: RemovalWarning) -> String {
    switch warning {
    case .danglingReference(let edge):
      return "\(describe(edge.from)) lists a missing \(describe(edge.to)) in \(edge.field)."
    case .revealsShadowed(let node, let scope):
      return "Removing \(describe(node)) reveals the \(scope.rawValue) one."
    case .unlinkSourceRemoved(let edge):
      return "\(describe(edge.from)) is removed, so its \(edge.field) link goes with it."
    case .contractNotEvaluated(let session):
      return "\(describe(session)) didn't resolve before this removal, so it wasn't checked."
    case .unseenProjects:
      return "Projects that aren't open may use these global items."
    }
  }

  static func rejection(_ rejection: RemovalRejection) -> String {
    switch rejection {
    case .unknownRoot(let node), .unknownKeep(let node), .unknownInclude(let node):
      return "\(describe(node)) isn't in the library."
    case .missingProvenance(let node):
      return "No file location is known for \(describe(node))."
    case .unlinkNotInGraph(let edge):
      return "\(describe(edge.from)) doesn't list \(describe(edge.to)) in \(edge.field)."
    case .unlinkRequiredField(let edge):
      return "\(edge.field) on \(describe(edge.from)) is required and can't be unlinked."
    case .unlinkCrossScope(let edge):
      return "\(describe(edge.from)) and \(describe(edge.to)) are in different scopes."
    case .unlinkTargetNotRemoved(let edge):
      return "\(describe(edge.to)) isn't being removed, so it can't be unlinked."
    }
  }
}
