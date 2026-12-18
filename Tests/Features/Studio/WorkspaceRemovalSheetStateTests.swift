import ContextWorkspaceCore
import Foundation
import Testing

@testable import ContextCore
@testable import StudioFeatures

/// The removal sheet's row model and Apply gate, from plans the real planner builds over an in-memory library.
///
/// The library: session `s` (the root) and session `o` use directive `d`; `s` alone uses persona `p`, which lists
/// kit `k`, which lists skill `sk`. Session `o` uses persona `p2`.
struct WorkspaceRemovalSheetStateTests {
  // MARK: - Rows

  @Test
  func rowsMergeRemovalsAndRetainedSortedByTypeThenID() {
    let rows = WorkspaceRemovalSheetState.rows(for: plan(RemovalRequest(roots: [s])))

    #expect(rows.map(\.node) == [s, p, k, d, sk])
    #expect(rows.map(\.isRemoved) == [true, true, true, false, true])
  }

  @Test
  func rowReasonsReadAsOneLine() {
    let rows = rowsByNode(plan(RemovalRequest(roots: [s])))

    #expect(rows[s]?.reasonText == "Selected")
    #expect(rows[p]?.reasonText == "Only used by session s")
    #expect(rows[k]?.reasonText == "Only used by persona p")
    #expect(rows[d]?.reasonText == "Used by session o")
    #expect(rows[d]?.title == "directive d")
  }

  @Test
  func reasonTextCoversEveryReason() {
    let a = node(.session, "a")
    let b = node(.session, "b")

    #expect(WorkspaceRemovalText.reason(.requiredByRoot([p])) == "Required by persona p")
    #expect(WorkspaceRemovalText.reason(.keptWith([a])) == "Kept with session a")
    #expect(WorkspaceRemovalText.reason(.keptByUser) == "Kept")
    #expect(WorkspaceRemovalText.reason(.otherScope([a])) == "In a different scope from session a")
    #expect(WorkspaceRemovalText.reason(.cleanupOff) == "Nothing else will use it")
    #expect(
      WorkspaceRemovalText.reason(.usedBy([a, b, o, s, d]))
        == "Used by session a, session b, session o and 2 more"
    )
  }

  @Test
  func requiredSharedKeptWithAndOtherScopeRowsAreLocked() {
    let request = RemovalRequest(roots: [s])
    for reason in [RemovalReason.requiredByRoot([p]), .usedBy([o]), .keptWith([s]), .otherScope([s])] {
      let row = WorkspaceRemovalRow(node: k, reason: reason, isRemoved: false)
      #expect(row.isLocked)
      #expect(WorkspaceRemovalSheetState.request(request, toggling: row) == nil)
    }

    for reason in [RemovalReason.selected, .keptByUser, .onlyUsedBy([s]), .cleanupOff] {
      #expect(!WorkspaceRemovalRow(node: k, reason: reason, isRemoved: false).isLocked)
    }
  }

  // MARK: - Toggles

  @Test
  func uncheckingTheRootKeepsItAndCheckingItAgainRestoresThePlan() throws {
    let original = RemovalRequest(roots: [s])
    let unchecked = try toggle(original, s)

    #expect(unchecked.keep == [s])
    let rows = rowsByNode(plan(unchecked))
    #expect(rows[s]?.isRemoved == false)
    #expect(rows[s]?.reason == .keptByUser)
    #expect(rows[p]?.reason == .keptWith([s]))
    #expect(rows[p]?.isLocked == true)

    let rechecked = try toggle(unchecked, s)
    #expect(rechecked == original)
    #expect(plan(rechecked) == plan(original))
  }

  @Test
  func uncheckingAnOnlyUsedByItemKeepsItAndCheckingItRemovesTheKeep() throws {
    let original = RemovalRequest(roots: [s])
    let unchecked = try toggle(original, p)

    #expect(unchecked.keep == [p])
    #expect(unchecked.include.isEmpty)
    let rows = rowsByNode(plan(unchecked))
    #expect(rows[p]?.reason == .keptByUser)
    #expect(rows[k]?.reason == .keptWith([p]))

    #expect(try toggle(unchecked, p) == original)
  }

  @Test
  func withCleanupOffCheckingIncludesAndUncheckingAnIncludedItemDropsTheInclude() throws {
    let cleanupOff = RemovalRequest(roots: [s], cleanup: false)
    var rows = rowsByNode(plan(cleanupOff))
    #expect(rows[p]?.reason == .cleanupOff)
    #expect(rows[p]?.isRemoved == false)
    #expect(rows[k]?.reason == .keptWith([p]))

    let withPersona = try toggle(cleanupOff, p)
    #expect(withPersona.include == [p])
    rows = rowsByNode(plan(withPersona))
    #expect(rows[p]?.reason == .onlyUsedBy([s]))
    #expect(rows[k]?.reason == .cleanupOff)

    let withKit = try toggle(withPersona, k)
    #expect(withKit.include == [p, k])
    #expect(rowsByNode(plan(withKit))[k]?.reason == .onlyUsedBy([p]))

    // Unchecking an included item drops the include rather than adding a keep.
    let withoutKit = try toggle(withKit, k)
    #expect(withoutKit == withPersona)

    let withoutPersona = try toggle(withPersona, p)
    #expect(withoutPersona == cleanupOff)
    #expect(withoutPersona.keep.isEmpty)
  }

  @Test
  func uncheckingAnItemIncludedBeforeCleanupWasTurnedOnUnchecksIt() throws {
    var request = try toggle(RemovalRequest(roots: [s], cleanup: false), p)
    request.cleanup = true
    #expect(rowsByNode(plan(request))[p]?.reason == .onlyUsedBy([s]))

    let unchecked = try toggle(request, p)

    #expect(rowsByNode(plan(unchecked))[p]?.isRemoved == false)
    #expect(unchecked.include.isEmpty)
    #expect(unchecked.keep == [p])
  }

  @Test
  func checkingAnItemKeptBeforeCleanupWasTurnedOffChecksIt() throws {
    var request = try toggle(RemovalRequest(roots: [s]), p)
    request.cleanup = false
    #expect(rowsByNode(plan(request))[p]?.reason == .keptByUser)

    let checked = try toggle(request, p)

    #expect(rowsByNode(plan(checked))[p]?.isRemoved == true)
    #expect(checked.keep.isEmpty)
    #expect(checked.include == [p])
  }

  @Test
  func checkingAKeptRootWithCleanupOffOnlyDropsTheKeep() throws {
    let request = try toggle(RemovalRequest(roots: [s], cleanup: false), s)
    let checked = try toggle(request, s)

    #expect(checked == RemovalRequest(roots: [s], cleanup: false))
  }

  @Test
  func stopsAndWarningsReadAsSentences() {
    let edge = ReferenceEdge(from: p, to: k, field: "defaultKitIds")

    #expect(
      WorkspaceRemovalText.blocker(RemovalBlocker(node: k, referrer: p, kind: .keptReferrer, clearingUnlinks: []))
        == "persona p still lists kit k and is kept."
    )
    #expect(
      WorkspaceRemovalText.blocker(
        RemovalBlocker(node: k, referrer: p, kind: .otherScopeReferrer, clearingUnlinks: [])
      ) == "persona p, in another scope, still uses kit k."
    )
    #expect(
      WorkspaceRemovalText.hardStop(RemovalHardStop(session: o, kind: .unauthorizedRequiredSkills(["a", "b"])))
        == "session o would require skills it isn't allowed: a, b."
    )
    #expect(
      WorkspaceRemovalText.hardStop(RemovalHardStop(session: o, kind: .unresolvedContract))
        == "session o would no longer resolve."
    )
    #expect(
      WorkspaceRemovalText.conflict(RemovalConflict(session: o, requiredBy: [p]))
        == "session o can't be kept: persona p requires it."
    )
    #expect(
      WorkspaceRemovalText.warning(.danglingReference(edge))
        == "persona p lists a missing kit k in defaultKitIds."
    )
    #expect(
      WorkspaceRemovalText.warning(.revealsShadowed(p, scope: .global)) == "Removing persona p reveals the global one."
    )
    #expect(
      WorkspaceRemovalText.warning(.unlinkSourceRemoved(edge))
        == "persona p is removed, so its defaultKitIds link goes with it."
    )
    #expect(
      WorkspaceRemovalText.warning(.contractNotEvaluated(o))
        == "session o didn't resolve before this removal, so it wasn't checked."
    )
    #expect(WorkspaceRemovalText.warning(.unseenProjects) == "Projects that aren't open may use these global items.")
    #expect(WorkspaceRemovalText.rejection(.unknownKeep(p)) == "persona p isn't in the library.")
    #expect(WorkspaceRemovalText.rejection(.missingProvenance(p)) == "No file location is known for persona p.")
    #expect(
      WorkspaceRemovalText.rejection(.unlinkNotInGraph(edge)) == "persona p doesn't list kit k in defaultKitIds."
    )
    #expect(
      WorkspaceRemovalText.rejection(.unlinkRequiredField(edge))
        == "defaultKitIds on persona p is required and can't be unlinked."
    )
    #expect(
      WorkspaceRemovalText.rejection(.unlinkCrossScope(edge)) == "persona p and kit k are in different scopes."
    )
    #expect(
      WorkspaceRemovalText.rejection(.unlinkTargetNotRemoved(edge))
        == "kit k isn't being removed, so it can't be unlinked."
    )
  }

  // MARK: - Apply gate

  @Test
  func applyNeedsAnApplicablePlanWithRemovalsAndAFingerprint() {
    var state = loadedState(plan(RemovalRequest(roots: [s])), fingerprint: "abc")
    #expect(state.canApply)

    state.fingerprint = nil
    #expect(!state.canApply)

    state.fingerprint = "abc"
    state.isApplying = true
    #expect(!state.canApply)
  }

  @Test
  func applyIsDisabledForAPlanThatIsNotApplicable() {
    let blocked = RemovalPlan(
      removals: [RemovalItem(node: s, reason: .selected)],
      retained: [],
      unlinks: [],
      blockers: [RemovalBlocker(node: s, referrer: d, kind: .workstreamReferrer, clearingUnlinks: [])],
      hardStops: [],
      conflicts: [],
      warnings: [],
      rejections: [],
      affectedSessions: [],
      dependencies: []
    )

    #expect(!blocked.isApplicable)
    #expect(!loadedState(blocked, fingerprint: "abc").canApply)
    #expect(
      WorkspaceRemovalText.blocker(blocked.blockers[0]) == "directive d's workstream lists session s."
    )
  }

  @Test
  func titleNamesOneRootAndCountsSeveral() {
    let url = URL(fileURLWithPath: "/Workspace")

    #expect(
      WorkspaceRemovalSheetState(workspaceURL: url, request: RemovalRequest(roots: [s])).title == "Remove session “s”"
    )
    #expect(
      WorkspaceRemovalSheetState(workspaceURL: url, request: RemovalRequest(roots: [s, o])).title == "Remove 2 sessions"
    )
    #expect(
      WorkspaceRemovalSheetState(workspaceURL: url, request: RemovalRequest(roots: [s, p])).title == "Remove 2 items"
    )
  }

  @Test
  func applyIsDisabledWhenNothingIsRemoved() throws {
    let kept = plan(try toggle(RemovalRequest(roots: [s]), s))

    #expect(kept.isApplicable)
    #expect(kept.removals.isEmpty)
    #expect(!loadedState(kept, fingerprint: "abc").canApply)
    #expect(loadedState(kept, fingerprint: "abc").applyTitle == "Move to Trash")
  }

  // MARK: - Fixtures

  private let s = node(.session, "s")
  private let o = node(.session, "o")
  private let p = node(.persona, "p")
  private let k = node(.kit, "k")
  private let d = node(.directive, "d")
  private let sk = node(.skill, "sk")

  private func plan(_ request: RemovalRequest) -> RemovalPlan {
    let personas = [persona("p", kits: ["k"]), persona("p2")]
    let sessions = [
      SessionFile(id: "s", personaId: "p", directiveId: "d", kitOverrides: nil),
      SessionFile(id: "o", personaId: "p2", directiveId: "d", kitOverrides: nil),
    ]
    let registry = Registry(
      personasById: Dictionary(uniqueKeysWithValues: personas.map { ($0.id, $0) }),
      kitsById: ["k": Kit(id: "k", version: "1.0", name: "k", summary: "", skillIds: ["sk"])],
      directivesById: ["d": directive("d")],
      skillsById: [
        "sk": Skill(id: "sk", version: "1.0", name: "sk", description: "", capabilities: nil, triggerRules: nil)
      ]
    )
    let nodes = [s, o, p, node(.persona, "p2"), k, d, sk]
    let provenance = Dictionary(
      uniqueKeysWithValues: nodes.map { ($0, RemovalProvenance(scope: .project, paths: ["\($0.type)/\($0.id).json"])) }
    )
    return RemovalPlanner.plan(request, registry: registry, sessions: sessions, provenance: provenance)
  }

  private func rowsByNode(_ plan: RemovalPlan) -> [ReferenceNode: WorkspaceRemovalRow] {
    Dictionary(uniqueKeysWithValues: WorkspaceRemovalSheetState.rows(for: plan).map { ($0.node, $0) })
  }

  /// Flips `node`'s row in the plan `request` gives.
  private func toggle(_ request: RemovalRequest, _ node: ReferenceNode) throws -> RemovalRequest {
    let row = try #require(rowsByNode(plan(request))[node])
    return try #require(WorkspaceRemovalSheetState.request(request, toggling: row))
  }

  private func loadedState(_ plan: RemovalPlan, fingerprint: String?) -> WorkspaceRemovalSheetState {
    var state = WorkspaceRemovalSheetState(
      workspaceURL: URL(fileURLWithPath: "/Workspace"),
      request: RemovalRequest(roots: [s])
    )
    state.plan = plan
    state.fingerprint = fingerprint
    state.isLoading = false
    return state
  }
}

private func node(_ type: ReferenceEntityType, _ id: String) -> ReferenceNode {
  ReferenceNode(type: type, id: id)
}

private func persona(_ id: String, kits: [String] = []) -> Persona {
  Persona(
    id: id,
    version: "1.0",
    name: id,
    summary: "",
    responsibilities: [],
    values: [],
    nonGoals: [],
    defaultKitIds: kits,
    allowedSkillIds: [],
    forbiddenSkillIds: [],
    forbiddenCapabilities: nil
  )
}

private func directive(_ id: String) -> Directive {
  Directive(
    id: id,
    version: "1.0",
    title: id,
    goal: "",
    steps: [],
    acceptanceCriteria: [],
    verification: [],
    requiresSkillIds: [],
    workstream: nil
  )
}
