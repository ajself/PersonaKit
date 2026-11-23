import Foundation
import Testing

@testable import ContextCore

struct RemovalPlannerTests {
  // MARK: - 1. Session roots

  @Test
  func removingSessionsSweepsWhatOnlyTheyUseAndKeepsWhatARemainingSessionUses() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"], allowed: ["sk"])]
    library.kits = [kit("k", skills: ["sk"])]
    library.directives = [directive("d1", requires: ["x1"]), directive("d2", requires: ["x2"])]
    library.skills = [skill("sk"), skill("x1"), skill("x2")]
    library.sessions = [session("s1", persona: "p", directive: "d1"), session("s2", persona: "p", directive: "d2")]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s1")]))

    #expect(
      plan.removals == [
        item(.session, "s1", .selected),
        item(.directive, "d1", .onlyUsedBy([node(.session, "s1")])),
        item(.skill, "x1", .onlyUsedBy([node(.directive, "d1")])),
      ]
    )
    #expect(plan.retained == [item(.persona, "p", .usedBy([node(.session, "s2")]))])
    #expect(plan.blockers.isEmpty)
    #expect(plan.isApplicable)
    #expect(
      plan.dependencies == [
        RemovalFileReference(scope: .project, path: "Packs/directives/d1.directive.json"),
        RemovalFileReference(scope: .project, path: "Packs/skills/x1.skill.json"),
        RemovalFileReference(scope: .project, path: "Sessions/s1.session.json"),
      ]
    )
  }

  // MARK: - 2. Persona roots lock in sessions

  @Test
  func removingAPersonaLocksInEverySessionNamingItAndSweepsTheirExclusiveDirectives() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"], allowed: ["sk"]), persona("q")]
    library.kits = [kit("k", skills: ["sk"])]
    library.directives = [directive("d1"), directive("shared")]
    library.skills = [skill("sk")]
    library.sessions = [
      session("s1", persona: "p", directive: "d1"),
      session("s2", persona: "p", directive: "shared"),
      session("s3", persona: "q", directive: "shared"),
    ]

    let plan = library.plan(RemovalRequest(roots: [node(.persona, "p")]))

    #expect(
      plan.removals == [
        item(.session, "s1", .requiredByRoot([node(.persona, "p")])),
        item(.session, "s2", .requiredByRoot([node(.persona, "p")])),
        item(.persona, "p", .selected),
        item(.kit, "k", .onlyUsedBy([node(.persona, "p")])),
        item(.directive, "d1", .onlyUsedBy([node(.session, "s1")])),
        item(.skill, "sk", .onlyUsedBy([node(.persona, "p"), node(.kit, "k")])),
      ]
    )
    #expect(plan.retained == [item(.directive, "shared", .usedBy([node(.session, "s3")]))])
    #expect(plan.isApplicable)
  }

  // MARK: - 3. Keeping cascades

  @Test
  func keepingAnExclusivePersonaKeepsItsKitsAndSkillsAndAKeptRootIsKept() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"], allowed: ["sk"])]
    library.kits = [kit("k", skills: ["sk"])]
    library.directives = [directive("d")]
    library.skills = [skill("sk")]
    library.sessions = [session("s1", persona: "p", directive: "d")]

    let downstreamKeep = library.plan(RemovalRequest(roots: [node(.session, "s1")], keep: [node(.persona, "p")]))

    #expect(
      downstreamKeep.removals == [
        item(.session, "s1", .selected),
        item(.directive, "d", .onlyUsedBy([node(.session, "s1")])),
      ]
    )
    #expect(
      downstreamKeep.retained == [
        item(.persona, "p", .keptByUser),
        item(.kit, "k", .keptWith([node(.persona, "p")])),
        item(.skill, "sk", .keptWith([node(.persona, "p"), node(.kit, "k")])),
      ]
    )
    #expect(downstreamKeep.isApplicable)

    let rootKeep = library.plan(
      RemovalRequest(roots: [node(.session, "s1"), node(.persona, "p")], keep: [node(.persona, "p")])
    )

    #expect(rootKeep.removals.map(\.node) == [node(.session, "s1"), node(.directive, "d")])
    #expect(rootKeep.retained.first == item(.persona, "p", .keptByUser))
    #expect(rootKeep.conflicts.isEmpty)
    #expect(rootKeep.isApplicable)
  }

  // MARK: - 4. Cleanup off

  @Test
  func cleanupOffRemovesOnlyRootsAndLockedInSessionsAndHonorsRemovableIncludes() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"]), persona("q")]
    library.kits = [kit("k")]
    library.directives = [directive("d"), directive("shared")]
    library.sessions = [
      session("s1", persona: "p", directive: "d"),
      session("s3", persona: "p", directive: "shared"),
      session("s2", persona: "q", directive: "shared"),
    ]

    let plain = library.plan(RemovalRequest(roots: [node(.persona, "p")], cleanup: false))

    #expect(
      plain.removals == [
        item(.session, "s1", .requiredByRoot([node(.persona, "p")])),
        item(.session, "s3", .requiredByRoot([node(.persona, "p")])),
        item(.persona, "p", .selected),
      ]
    )
    #expect(
      plain.retained == [
        item(.kit, "k", .cleanupOff),
        item(.directive, "d", .cleanupOff),
        item(.directive, "shared", .usedBy([node(.session, "s2")])),
      ]
    )

    let included = library.plan(
      RemovalRequest(
        roots: [node(.persona, "p")],
        include: [node(.directive, "d"), node(.directive, "shared")],
        cleanup: false
      )
    )

    #expect(included.removals.contains(item(.directive, "d", .onlyUsedBy([node(.session, "s1")]))))
    #expect(included.retained.contains(item(.directive, "shared", .usedBy([node(.session, "s2")]))))
    #expect(included.retained.contains(item(.kit, "k", .cleanupOff)))
    #expect(included.isApplicable)
  }

  // MARK: - 5. Blockers and list unlinks

  @Test
  func aKitRootListedByAKeptPersonaBlocksUntilTheEdgeIsUnlinked() {
    var library = Library()
    library.personas = [persona("p", kits: ["k", "k2"], allowed: ["sa"])]
    library.kits = [kit("k", skills: ["sa"]), kit("k2")]
    library.directives = [directive("d")]
    library.skills = [skill("sa")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let defaultKitEdge = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))

    let blocked = library.plan(RemovalRequest(roots: [node(.kit, "k")]))

    #expect(
      blocked.blockers == [
        RemovalBlocker(
          node: node(.kit, "k"),
          referrer: node(.persona, "p"),
          kind: .keptReferrer,
          clearingUnlinks: [RemovalUnlink(edge: defaultKitEdge)]
        )
      ]
    )
    #expect(blocked.removals == [item(.kit, "k", .selected)])
    #expect(blocked.retained == [item(.skill, "sa", .usedBy([node(.persona, "p")]))])
    #expect(!blocked.isApplicable)

    let unlinked = library.plan(RemovalRequest(roots: [node(.kit, "k")], unlink: [defaultKitEdge]))

    #expect(unlinked.blockers.isEmpty)
    #expect(unlinked.unlinks == [RemovalUnlink(edge: defaultKitEdge)])
    #expect(unlinked.removals == [item(.kit, "k", .selected)])
    #expect(
      unlinked.affectedSessions == [RemovalAffectedSession(session: node(.session, "s"), edges: [defaultKitEdge])]
    )
    #expect(unlinked.hardStops.isEmpty)
    #expect(unlinked.isApplicable)
    #expect(
      unlinked.dependencies.contains(RemovalFileReference(scope: .project, path: "Packs/personas/p.persona.json"))
    )
  }

  @Test
  func kitOverrideUnlinkAffectsOnlyThatSession() {
    var library = Library()
    library.personas = [persona("p")]
    library.kits = [kit("k3")]
    library.directives = [directive("d")]
    library.sessions = [
      session("s1", persona: "p", directive: "d"),
      session("s2", persona: "p", directive: "d", overrides: ["k3"]),
    ]
    let overrideEdge = edge(node(.session, "s2"), "kitOverrides", node(.kit, "k3"))

    let blocked = library.plan(RemovalRequest(roots: [node(.kit, "k3")]))
    #expect(blocked.blockers.map(\.clearingUnlinks) == [[RemovalUnlink(edge: overrideEdge)]])

    let unlinked = library.plan(RemovalRequest(roots: [node(.kit, "k3")], unlink: [overrideEdge]))
    #expect(unlinked.blockers.isEmpty)
    #expect(unlinked.unlinks == [RemovalUnlink(edge: overrideEdge)])
    #expect(
      unlinked.affectedSessions == [RemovalAffectedSession(session: node(.session, "s2"), edges: [overrideEdge])]
    )
    #expect(unlinked.isApplicable)
  }

  @Test
  func kitSkillUnlinkAffectsEverySessionResolvingThatKit() {
    var library = Library()
    library.personas = [persona("p", kits: ["k2"]), persona("q"), persona("r")]
    library.kits = [kit("k2", skills: ["sx"])]
    library.directives = [directive("d")]
    library.skills = [skill("sx")]
    library.sessions = [
      session("s", persona: "p", directive: "d"),
      session("s4", persona: "q", directive: "d", overrides: ["k2"]),
      session("s5", persona: "r", directive: "d"),
    ]
    let kitSkillEdge = edge(node(.kit, "k2"), "skillIds", node(.skill, "sx"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "sx")], unlink: [kitSkillEdge]))

    #expect(plan.blockers.isEmpty)
    #expect(plan.unlinks == [RemovalUnlink(edge: kitSkillEdge)])
    #expect(
      plan.affectedSessions == [
        RemovalAffectedSession(session: node(.session, "s"), edges: [kitSkillEdge]),
        RemovalAffectedSession(session: node(.session, "s4"), edges: [kitSkillEdge]),
      ]
    )
    #expect(plan.hardStops.isEmpty)
    #expect(plan.isApplicable)
  }

  // MARK: - 6. Hard stop

  @Test
  func unlinkingAnAllowedSkillAKeptSessionRequiresThroughItsDirectiveIsAHardStop() {
    var library = Library()
    library.personas = [persona("p", allowed: ["K"])]
    library.directives = [directive("d", requires: ["K"])]
    library.skills = [skill("K")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))
    let requiresEdge = edge(node(.directive, "d"), "requiresSkillIds", node(.skill, "K"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge]))

    #expect(
      plan.hardStops == [
        RemovalHardStop(session: node(.session, "s"), kind: .unauthorizedRequiredSkills(["K"]))
      ]
    )
    #expect(plan.blockers.map(\.referrer) == [node(.directive, "d")])
    #expect(!plan.isApplicable)

    let alsoUnlinksRequirement = library.plan(
      RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge, requiresEdge])
    )

    #expect(alsoUnlinksRequirement.hardStops.isEmpty)
    #expect(alsoUnlinksRequirement.blockers.isEmpty)
    #expect(alsoUnlinksRequirement.isApplicable)
  }

  @Test
  func unlinkingAnAllowedSkillAKeptSessionRequiresThroughAResolvedKitIsAHardStop() {
    var library = Library()
    library.personas = [persona("p", kits: ["kk"], allowed: ["K"])]
    library.kits = [kit("kk", skills: ["K"])]
    library.directives = [directive("d")]
    library.skills = [skill("K")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))
    let kitEdge = edge(node(.kit, "kk"), "skillIds", node(.skill, "K"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge]))

    #expect(
      plan.hardStops == [
        RemovalHardStop(session: node(.session, "s"), kind: .unauthorizedRequiredSkills(["K"]))
      ]
    )

    let alsoUnlinksKit = library.plan(RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge, kitEdge]))
    #expect(alsoUnlinksKit.hardStops.isEmpty)
    #expect(alsoUnlinksKit.isApplicable)
  }

  @Test
  func unlinkingAnAllowedGroundingSkillIsNotAHardStop() {
    var library = Library()
    library.personas = [persona("p", kits: ["kk"], allowed: ["K"])]
    library.kits = [kit("kk", skills: ["K"])]
    library.directives = [directive("d", requires: ["K"])]
    library.skills = [skill("K", grounding: true)]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge]))

    #expect(plan.hardStops.isEmpty)
    #expect(plan.blockers.map(\.referrer) == [node(.kit, "kk"), node(.directive, "d")])
  }

  // MARK: - 7. forbiddenSkillIds

  @Test
  func aForbiddenSkillEdgeIsFlaggedUncheckedByDefaultAndOtherwiseUnlinksNormally() {
    var library = Library()
    library.personas = [persona("p", forbidden: ["F"])]
    library.directives = [directive("d")]
    library.skills = [skill("F")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let forbiddenEdge = edge(node(.persona, "p"), "forbiddenSkillIds", node(.skill, "F"))

    let blocked = library.plan(RemovalRequest(roots: [node(.skill, "F")]))

    #expect(
      blocked.blockers == [
        RemovalBlocker(
          node: node(.skill, "F"),
          referrer: node(.persona, "p"),
          kind: .keptReferrer,
          clearingUnlinks: [RemovalUnlink(edge: forbiddenEdge)]
        )
      ]
    )
    #expect(blocked.blockers.first?.clearingUnlinks.first?.note == .leaveUncheckedByDefault)

    let unlinked = library.plan(RemovalRequest(roots: [node(.skill, "F")], unlink: [forbiddenEdge]))

    #expect(unlinked.blockers.isEmpty)
    #expect(unlinked.unlinks == [RemovalUnlink(edge: forbiddenEdge)])
    #expect(
      unlinked.affectedSessions == [RemovalAffectedSession(session: node(.session, "s"), edges: [forbiddenEdge])]
    )
    #expect(unlinked.isApplicable)
  }

  // MARK: - 8. requiresSkillIds

  @Test
  func unlinkingARequiredSkillIsAllowedAndFlagged() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("d", requires: ["R"])]
    library.skills = [skill("R")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let requiresEdge = edge(node(.directive, "d"), "requiresSkillIds", node(.skill, "R"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "R")], unlink: [requiresEdge]))

    #expect(plan.unlinks == [RemovalUnlink(edge: requiresEdge)])
    #expect(plan.unlinks.first?.note == .directiveStepsMayNameSkill)
    #expect(plan.affectedSessions.map(\.session) == [node(.session, "s")])
    #expect(plan.hardStops.isEmpty)
    #expect(plan.isApplicable)
  }

  // MARK: - 9. Rejected inputs

  @Test
  func everyRejectedInputIsReportedInThePlan() {
    var library = Library()
    library.personas = [persona("p", kits: ["ghost"], allowed: ["sa"])]
    library.kits = [kit("k")]
    library.directives = [directive("d")]
    library.skills = [skill("sa"), skill("nameless")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    library.withoutProvenance = [node(.skill, "nameless")]

    let requiredEdge = edge(node(.session, "s"), "personaId", node(.persona, "p"))
    let unknownEdge = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))
    let danglingEdge = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "ghost"))
    let keptTargetEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "sa"))

    let plan = library.plan(
      RemovalRequest(
        roots: [node(.kit, "k"), node(.skill, "nameless"), node(.kit, "missing-root")],
        keep: [node(.persona, "missing-keep")],
        include: [node(.skill, "missing-include")],
        unlink: [requiredEdge, unknownEdge, danglingEdge, keptTargetEdge]
      )
    )

    #expect(
      plan.rejections == [
        .unknownRoot(node(.kit, "missing-root")),
        .unknownKeep(node(.persona, "missing-keep")),
        .unknownInclude(node(.skill, "missing-include")),
        .missingProvenance(node(.skill, "nameless")),
        .unlinkNotInGraph(danglingEdge),
        .unlinkNotInGraph(unknownEdge),
        .unlinkRequiredField(requiredEdge),
        .unlinkTargetNotRemoved(keptTargetEdge),
      ]
    )
    #expect(plan.warnings == [.danglingReference(danglingEdge)])
    #expect(plan.removals.map(\.node) == [node(.kit, "k"), node(.skill, "nameless")])
    #expect(!plan.isApplicable)
  }

  @Test
  func anUnlinkAcrossScopesIsRejected() {
    var library = Library()
    library.personas = [persona("g", kits: ["k"])]
    library.kits = [kit("k")]
    library.scopes = [node(.persona, "g"): .global]
    let crossEdge = edge(node(.persona, "g"), "defaultKitIds", node(.kit, "k"))

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k")], unlink: [crossEdge]))

    #expect(plan.rejections == [.unlinkCrossScope(crossEdge)])
    #expect(plan.unlinks.isEmpty)
    #expect(plan.blockers.map(\.kind) == [.otherScopeReferrer])
  }

  // MARK: - 10. Conflicts

  @Test
  func keepingASessionAPersonaRootLocksInIsAConflict() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("d")]
    library.sessions = [session("s1", persona: "p", directive: "d")]

    let plan = library.plan(RemovalRequest(roots: [node(.persona, "p")], keep: [node(.session, "s1")]))

    #expect(plan.conflicts == [RemovalConflict(session: node(.session, "s1"), requiredBy: [node(.persona, "p")])])
    #expect(plan.removals.contains(item(.session, "s1", .requiredByRoot([node(.persona, "p")]))))
    #expect(!plan.isApplicable)
  }

  // MARK: - 11. Scope

  @Test
  func aDownstreamItemInAnotherScopeIsRetained() {
    var library = Library()
    library.personas = [persona("gp")]
    library.directives = [directive("d")]
    library.sessions = [session("s", persona: "gp", directive: "d")]
    library.scopes = [node(.persona, "gp"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s")]))

    #expect(plan.removals.map(\.node) == [node(.session, "s"), node(.directive, "d")])
    #expect(plan.retained == [item(.persona, "gp", .otherScope([node(.session, "s")]))])
    #expect(plan.isApplicable)
  }

  @Test
  func aReferrerInAnotherScopeBlocksAndIsNeverLockedIn() {
    var library = Library()
    library.personas = [persona("g", kits: ["k"]), persona("pp")]
    library.kits = [kit("k")]
    library.directives = [directive("gd")]
    library.sessions = [session("gs", persona: "pp", directive: "gd")]
    library.scopes = [
      node(.persona, "g"): .global,
      node(.directive, "gd"): .global,
      node(.session, "gs"): .global,
    ]

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k"), node(.persona, "pp")]))

    #expect(
      plan.blockers == [
        RemovalBlocker(
          node: node(.persona, "pp"),
          referrer: node(.session, "gs"),
          kind: .otherScopeReferrer,
          clearingUnlinks: []
        ),
        RemovalBlocker(
          node: node(.kit, "k"),
          referrer: node(.persona, "g"),
          kind: .otherScopeReferrer,
          clearingUnlinks: []
        ),
      ]
    )
    #expect(!plan.removals.contains { $0.node == node(.session, "gs") })
    #expect(!plan.isApplicable)
  }

  @Test
  func anOtherScopeReferrerDoesNotBlockWhenTheRemovedItemShadowsWhatItWillResolveTo() {
    var library = Library()
    library.personas = [persona("g", kits: ["k"]), persona("pp")]
    library.kits = [kit("k")]
    library.directives = [directive("gd")]
    library.sessions = [session("gs", persona: "pp", directive: "gd")]
    library.scopes = [
      node(.persona, "g"): .global,
      node(.directive, "gd"): .global,
      node(.session, "gs"): .global,
    ]
    library.shadowed = [node(.kit, "k"): .global, node(.persona, "pp"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k"), node(.persona, "pp")]))

    #expect(plan.blockers.isEmpty)
    #expect(plan.removals.map(\.node) == [node(.persona, "pp"), node(.kit, "k")])
    #expect(plan.isApplicable)
  }

  @Test
  func theWalkThroughAnItemCleanupOffHoldsStopsAtAnotherScope() {
    var library = Library()
    library.personas = [persona("p", kits: ["gk", "k"])]
    library.kits = [kit("gk", skills: ["gs"]), kit("k")]
    library.directives = [directive("d")]
    library.skills = [skill("gs")]
    library.sessions = [session("s1", persona: "p", directive: "d")]
    library.scopes = [node(.kit, "gk"): .global, node(.skill, "gs"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s1")], cleanup: false))

    #expect(plan.removals == [item(.session, "s1", .selected)])
    #expect(
      plan.retained == [
        item(.persona, "p", .cleanupOff),
        item(.kit, "gk", .otherScope([node(.persona, "p")])),
        item(.kit, "k", .keptWith([node(.persona, "p")])),
        item(.directive, "d", .cleanupOff),
      ]
    )
  }

  @Test
  func anItemWithARemovedReferrerInAnotherScopeIsOtherScopeEvenWhenAKeptReferrerUsesIt() {
    var library = Library()
    library.personas = [persona("gp", kits: ["gk"])]
    library.kits = [kit("gk")]
    library.directives = [directive("d1"), directive("d2")]
    library.sessions = [
      session("s1", persona: "gp", directive: "d1"),
      session("s2", persona: "gp", directive: "d2"),
    ]
    library.scopes = [node(.persona, "gp"): .global, node(.kit, "gk"): .global]

    let plan = library.plan(
      RemovalRequest(roots: [node(.session, "s1"), node(.session, "s2")], keep: [node(.session, "s2")])
    )

    #expect(
      plan.removals == [item(.session, "s1", .selected), item(.directive, "d1", .onlyUsedBy([node(.session, "s1")]))]
    )
    #expect(
      plan.retained == [
        item(.session, "s2", .keptByUser),
        item(.persona, "gp", .otherScope([node(.session, "s1"), node(.session, "s2")])),
        item(.directive, "d2", .keptWith([node(.session, "s2")])),
      ]
    )
    #expect(plan.isApplicable)
  }

  @Test
  func anItemWithARemovedReferrerInAnotherScopeIsOtherScopeEvenWhenSomethingOutsideUsesIt() {
    var library = Library()
    library.personas = [persona("gp")]
    library.directives = [directive("d"), directive("gd")]
    library.sessions = [
      session("s1", persona: "gp", directive: "d"),
      session("s9", persona: "gp", directive: "gd"),
    ]
    library.scopes = [
      node(.persona, "gp"): .global,
      node(.directive, "gd"): .global,
      node(.session, "s9"): .global,
    ]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s1")]))

    #expect(plan.retained == [item(.persona, "gp", .otherScope([node(.session, "s1")]))])
  }

  // MARK: - 11b. Workstreams

  @Test
  func aKeptDirectiveWhoseWorkstreamListsARemovedSessionBlocksIt() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("release", workstream: ["draft", "review"])]
    library.sessions = [
      session("draft", persona: "p", directive: "release"),
      session("review", persona: "p", directive: "release"),
    ]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "review")]))

    #expect(
      plan.blockers == [
        RemovalBlocker(
          node: node(.session, "review"),
          referrer: node(.directive, "release"),
          kind: .workstreamReferrer,
          clearingUnlinks: []
        )
      ]
    )
    #expect(
      plan.dependencies.contains(RemovalFileReference(scope: .project, path: "Packs/directives/release.directive.json"))
    )
    #expect(!plan.isApplicable)

    let both = library.plan(RemovalRequest(roots: [node(.session, "draft"), node(.session, "review")]))

    #expect(both.blockers.isEmpty)
    #expect(
      both.removals.contains(
        item(.directive, "release", .onlyUsedBy([node(.session, "draft"), node(.session, "review")]))
      )
    )
    #expect(both.isApplicable)
  }

  @Test
  func aWorkstreamInAnotherScopeBlocksUnlessTheRemovedSessionShadowsWhatItWillResolveTo() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("d"), directive("global-release", workstream: ["s"])]
    library.sessions = [session("s", persona: "p", directive: "d")]
    library.scopes = [node(.directive, "global-release"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s")]))

    #expect(
      plan.blockers == [
        RemovalBlocker(
          node: node(.session, "s"),
          referrer: node(.directive, "global-release"),
          kind: .workstreamReferrer,
          clearingUnlinks: []
        )
      ]
    )

    library.shadowed = [node(.session, "s"): .global]
    let shadowing = library.plan(RemovalRequest(roots: [node(.session, "s")]))

    #expect(shadowing.blockers.isEmpty)
    #expect(shadowing.isApplicable)
  }

  @Test
  func aSameScopeWorkstreamBlocksEvenWhenTheRemovedSessionShadowsAnother() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("d"), directive("release", workstream: ["s"])]
    library.sessions = [session("s", persona: "p", directive: "d")]
    library.shadowed = [node(.session, "s"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s")]))

    #expect(plan.blockers.map(\.referrer) == [node(.directive, "release")])
    #expect(plan.blockers.map(\.kind) == [.workstreamReferrer])
  }

  @Test
  func withCleanupOffAWorkstreamBlocksUntilItsDirectiveIsIncluded() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("release", workstream: ["draft", "review"])]
    library.sessions = [
      session("draft", persona: "p", directive: "release"),
      session("review", persona: "p", directive: "release"),
    ]
    let roots: Set = [node(.session, "draft"), node(.session, "review")]

    let plain = library.plan(RemovalRequest(roots: roots, cleanup: false))

    #expect(plain.blockers.map(\.node) == [node(.session, "draft"), node(.session, "review")])
    #expect(plain.blockers.allSatisfy { $0.referrer == node(.directive, "release") && $0.kind == .workstreamReferrer })

    let included = library.plan(RemovalRequest(roots: roots, include: [node(.directive, "release")], cleanup: false))

    #expect(included.blockers.isEmpty)
    #expect(included.isApplicable)
  }

  @Test
  func aLockedInSessionAWorkstreamListsBlocksAndKeepingItIsStillAConflict() {
    var library = Library()
    library.personas = [persona("p"), persona("q")]
    library.directives = [directive("d"), directive("release", workstream: ["s"])]
    library.sessions = [
      session("s", persona: "p", directive: "d"),
      session("t", persona: "q", directive: "release"),
    ]

    let plan = library.plan(RemovalRequest(roots: [node(.persona, "p")]))

    #expect(plan.removals.contains(item(.session, "s", .requiredByRoot([node(.persona, "p")]))))
    #expect(
      plan.blockers == [
        RemovalBlocker(
          node: node(.session, "s"),
          referrer: node(.directive, "release"),
          kind: .workstreamReferrer,
          clearingUnlinks: []
        )
      ]
    )

    let kept = library.plan(RemovalRequest(roots: [node(.persona, "p")], keep: [node(.session, "s")]))

    #expect(kept.conflicts == [RemovalConflict(session: node(.session, "s"), requiredBy: [node(.persona, "p")])])
    #expect(!kept.isApplicable)
  }

  // MARK: - 12. Warnings

  @Test
  func removingAShadowingItemWarnsAndAGlobalRemovalWarnsAboutUnseenProjects() {
    var library = Library()
    library.kits = [kit("k"), kit("gk")]
    library.scopes = [node(.kit, "gk"): .global]
    library.shadowed = [node(.kit, "k"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k"), node(.kit, "gk")]))

    #expect(
      plan.warnings == [
        .revealsShadowed(node(.kit, "k"), scope: .global),
        .unseenProjects,
      ]
    )
    #expect(plan.isApplicable)

    let projectOnly = library.plan(RemovalRequest(roots: [node(.kit, "k")]))
    #expect(projectOnly.warnings == [.revealsShadowed(node(.kit, "k"), scope: .global)])
  }

  // MARK: - 13. Pre-existing orphans

  @Test
  func preExistingOrphansNotReachedFromTheRootsAreNotSwept() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("d"), directive("lonely-directive")]
    library.skills = [skill("lonely-skill")]
    library.sessions = [session("s", persona: "p", directive: "d")]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s")]))

    #expect(plan.removals.map(\.node) == [node(.session, "s"), node(.persona, "p"), node(.directive, "d")])
    #expect(plan.retained.isEmpty)
  }

  // MARK: - 13b. Review gaps

  @Test
  func aNodeWithRemovedReferrersInBothScopesIsOtherScope() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"]), persona("gp", kits: ["k"])]
    library.kits = [kit("k")]
    library.scopes = [node(.persona, "gp"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.persona, "p"), node(.persona, "gp")]))

    #expect(plan.removals == [item(.persona, "gp", .selected), item(.persona, "p", .selected)])
    #expect(plan.retained == [item(.kit, "k", .otherScope([node(.persona, "gp")]))])
    #expect(plan.isApplicable)
  }

  @Test
  func aSameScopeReferrerOfAShadowingItemStillBlocks() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k")]
    library.shadowed = [node(.kit, "k"): .global]
    let kitEdge = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k")]))

    #expect(
      plan.blockers == [
        RemovalBlocker(
          node: node(.kit, "k"),
          referrer: node(.persona, "p"),
          kind: .keptReferrer,
          clearingUnlinks: [RemovalUnlink(edge: kitEdge)]
        )
      ]
    )
  }

  @Test
  func dependenciesCoverEveryPathInBothScopesAndUneditedReferrers() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k"), kit("gk")]
    library.skills = [skill("sk")]
    library.scopes = [node(.kit, "gk"): .global]
    library.extraPaths = [node(.skill, "sk"): ["Packs/skills/sk.md"]]

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k"), node(.kit, "gk"), node(.skill, "sk")]))

    #expect(
      plan.dependencies == [
        RemovalFileReference(scope: .project, path: "Packs/kits/k.kit.json"),
        RemovalFileReference(scope: .project, path: "Packs/personas/p.persona.json"),
        RemovalFileReference(scope: .project, path: "Packs/skills/sk.md"),
        RemovalFileReference(scope: .project, path: "Packs/skills/sk.skill.json"),
        RemovalFileReference(scope: .global, path: "Packs/kits/gk.kit.json"),
      ]
    )
  }

  @Test
  func anUnlinkWhoseEndpointHasNoProvenanceIsRejectedForTheMissingProvenance() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k")]
    library.withoutProvenance = [node(.persona, "p")]
    let kitEdge = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k")], unlink: [kitEdge]))

    #expect(plan.rejections == [.missingProvenance(node(.persona, "p"))])
    #expect(plan.unlinks.isEmpty)
    #expect(!plan.isApplicable)

    // With the target kept, nothing else makes the persona a dependency, so only the unlink screening catches it.
    library.kits.append(kit("other"))
    let keptTarget = library.plan(RemovalRequest(roots: [node(.kit, "other")], unlink: [kitEdge]))

    #expect(keptTarget.rejections == [.missingProvenance(node(.persona, "p"))])
    #expect(!keptTarget.isApplicable)
  }

  @Test
  func aPlanWithSeveralOfEveryListIsEqualForPermutedSessions() {
    var library = Library()
    library.personas = [
      persona("q1", kits: ["k1"]),
      persona("q2", kits: ["k2", "ghost"]),
      persona("q3", kits: ["k2"]),
    ]
    library.kits = [kit("k1"), kit("k2")]
    library.directives = [directive("d")]
    library.sessions = [
      session("s1", persona: "q1", directive: "d"),
      session("s3", persona: "q1", directive: "d"),
      session("s2", persona: "q2", directive: "d"),
    ]
    library.shadowed = [node(.kit, "k2"): .global]
    let unlink = edge(node(.persona, "q1"), "defaultKitIds", node(.kit, "k1"))
    let request = RemovalRequest(
      roots: [node(.kit, "k1"), node(.kit, "k2"), node(.kit, "missing-a"), node(.kit, "missing-b")],
      keep: [node(.persona, "missing-c"), node(.persona, "missing-d")],
      unlink: [unlink]
    )

    let forward = library.plan(request)
    let reversed = library.plan(request, sessions: library.sessions.reversed())

    #expect(forward == reversed)
    #expect(forward.blockers.map(\.referrer) == [node(.persona, "q2"), node(.persona, "q3")])
    #expect(
      forward.affectedSessions == [
        RemovalAffectedSession(session: node(.session, "s1"), edges: [unlink]),
        RemovalAffectedSession(session: node(.session, "s3"), edges: [unlink]),
      ]
    )
    #expect(
      forward.rejections == [
        .unknownRoot(node(.kit, "missing-a")),
        .unknownRoot(node(.kit, "missing-b")),
        .unknownKeep(node(.persona, "missing-c")),
        .unknownKeep(node(.persona, "missing-d")),
      ]
    )
    #expect(
      forward.warnings == [
        .danglingReference(edge(node(.persona, "q2"), "defaultKitIds", node(.kit, "ghost"))),
        .revealsShadowed(node(.kit, "k2"), scope: .global),
      ]
    )
  }

  @Test
  func aSkillForbiddenCapabilitiesAlreadyWithholdIsNotANewHardStop() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"], allowed: ["w", "a"], forbiddenCapabilities: ["write"])]
    library.kits = [kit("k", skills: ["w"])]
    library.directives = [directive("d")]
    library.skills = [skill("w", capabilities: ["write"]), skill("a")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "a"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "a")], unlink: [allowedEdge]))

    #expect(plan.affectedSessions.map(\.session) == [node(.session, "s")])
    #expect(plan.hardStops.isEmpty)
    #expect(plan.warnings.isEmpty)
    #expect(plan.isApplicable)
  }

  // MARK: - 14. Determinism

  @Test
  func permutedInputsProduceAnEqualSortedPlan() {
    var library = Library()
    library.personas = [persona("p", kits: ["k", "kb"], allowed: ["a", "b"], forbidden: ["c"])]
    library.kits = [kit("k", skills: ["a"]), kit("kb", skills: ["b"])]
    library.directives = [directive("d1", requires: ["a"]), directive("d2", requires: ["b"])]
    library.skills = [skill("a"), skill("b"), skill("c")]
    library.sessions = [
      session("s1", persona: "p", directive: "d1"),
      session("s2", persona: "p", directive: "d2", overrides: ["kb"]),
      session("s3", persona: "p", directive: "d1"),
    ]
    let unlinkList = [
      edge(node(.persona, "p"), "forbiddenSkillIds", node(.skill, "c")),
      edge(node(.persona, "p"), "defaultKitIds", node(.kit, "kb")),
      edge(node(.session, "s2"), "kitOverrides", node(.kit, "kb")),
    ]
    let rootList = [node(.kit, "kb"), node(.session, "s1"), node(.skill, "c")]

    let forward = library.plan(
      RemovalRequest(roots: Set(rootList), unlink: Set(unlinkList)),
      sessions: library.sessions
    )

    // A different capacity changes a Set's bucket layout, so it iterates in a different order.
    var reversedRoots = Set<ReferenceNode>(minimumCapacity: 256)
    for root in rootList.reversed() { reversedRoots.insert(root) }
    var reversedUnlinks = Set<ReferenceEdge>(minimumCapacity: 256)
    for unlink in unlinkList.reversed() { reversedUnlinks.insert(unlink) }

    let backward = library.plan(
      RemovalRequest(roots: reversedRoots, unlink: reversedUnlinks),
      sessions: library.sessions.reversed()
    )

    #expect(forward == backward)
    #expect(forward.removals.map(\.node) == forward.removals.map(\.node).sorted())
    #expect(forward.retained.map(\.node) == forward.retained.map(\.node).sorted())
    #expect(forward.unlinks.map(\.edge) == unlinkList.sorted())
    #expect(
      forward.unlinks.map(\.edge) == [
        edge(node(.session, "s2"), "kitOverrides", node(.kit, "kb")),
        edge(node(.persona, "p"), "defaultKitIds", node(.kit, "kb")),
        edge(node(.persona, "p"), "forbiddenSkillIds", node(.skill, "c")),
      ]
    )
    for affected in forward.affectedSessions {
      #expect(affected.edges == affected.edges.sorted())
    }
    #expect(forward.isApplicable)
  }

  // MARK: - Review regressions and edge paths

  @Test
  func whatTheWalkRemovedOnlyThroughABlockedRootStaysInTheHardStopPostState() {
    var library = Library()
    library.personas = [persona("p", kits: ["k1", "k2"])]
    library.kits = [kit("k1"), kit("k2", skills: ["s2"])]
    library.directives = [directive("d")]
    library.skills = [skill("s2")]
    library.sessions = [session("x", persona: "p", directive: "d")]

    let plan = library.plan(
      RemovalRequest(
        roots: [node(.kit, "k1"), node(.kit, "k2")],
        unlink: [edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k1"))]
      )
    )

    #expect(plan.blockers.map(\.node) == [node(.kit, "k2")])
    #expect(plan.hardStops.isEmpty)
  }

  @Test
  func anUnlinkAimedAtARetainedDownstreamItemIsRejectedAndLeavesItsReasonWhole() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k")]
    library.directives = [directive("d")]
    library.sessions = [session("s1", persona: "p", directive: "d")]
    let keptEdge = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))

    let kept = library.plan(
      RemovalRequest(roots: [node(.session, "s1")], keep: [node(.persona, "p")], unlink: [keptEdge])
    )

    #expect(kept.retained.contains(item(.kit, "k", .keptWith([node(.persona, "p")]))))
    #expect(kept.rejections == [.unlinkTargetNotRemoved(keptEdge)])

    var shared = Library()
    shared.personas = [persona("p2", allowed: ["S"]), persona("p3", allowed: ["S"])]
    shared.kits = [kit("K", skills: ["S"])]
    shared.skills = [skill("S")]
    let sharedEdge = edge(node(.persona, "p2"), "allowedSkillIds", node(.skill, "S"))

    let plan = shared.plan(RemovalRequest(roots: [node(.kit, "K")], unlink: [sharedEdge]))

    #expect(plan.retained == [item(.skill, "S", .usedBy([node(.persona, "p2"), node(.persona, "p3")]))])
    #expect(plan.rejections == [.unlinkTargetNotRemoved(sharedEdge)])
  }

  @Test
  func anAffectedSessionThatNeverResolvedIsReportedNotChecked() {
    var library = Library()
    library.personas = [persona("p", allowed: ["K"])]
    library.skills = [skill("K")]
    library.sessions = [session("s", persona: "p", directive: "missing-directive")]
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge]))

    #expect(
      plan.warnings == [
        .danglingReference(edge(node(.session, "s"), "directiveId", node(.directive, "missing-directive"))),
        .contractNotEvaluated(node(.session, "s")),
      ]
    )
    #expect(plan.hardStops.isEmpty)
  }

  @Test
  func anUnlinkWhoseSourceIsAlsoRemovedIsAWarning() {
    var library = Library()
    library.personas = [persona("p", allowed: ["K"])]
    library.skills = [skill("K")]
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))

    let plan = library.plan(RemovalRequest(roots: [node(.persona, "p"), node(.skill, "K")], unlink: [allowedEdge]))

    #expect(plan.warnings == [.unlinkSourceRemoved(allowedEdge)])
    #expect(plan.unlinks.isEmpty)
    #expect(plan.isApplicable)
  }

  @Test
  func aDownstreamNodeWithoutProvenanceIsRejectedAndRetained() {
    var library = Library()
    library.personas = [persona("p")]
    library.directives = [directive("d")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    library.withoutProvenance = [node(.persona, "p")]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "s")]))

    #expect(plan.rejections == [.missingProvenance(node(.persona, "p"))])
    #expect(plan.retained == [item(.persona, "p", .otherScope([node(.session, "s")]))])
    #expect(!plan.isApplicable)
  }

  @Test
  func anAffectedSessionThatStopsResolvingIsAHardStop() {
    // The revealed global kit's content isn't in the planner's inputs, so the post-state can't resolve it.
    var library = Library()
    library.personas = [persona("gp", kits: ["k"], allowed: ["gx"])]
    library.kits = [kit("k")]
    library.directives = [directive("gd")]
    library.skills = [skill("gx")]
    library.sessions = [session("gs", persona: "gp", directive: "gd")]
    library.scopes = [
      node(.persona, "gp"): .global,
      node(.skill, "gx"): .global,
      node(.directive, "gd"): .global,
      node(.session, "gs"): .global,
    ]
    library.shadowed = [node(.kit, "k"): .global]

    let plan = library.plan(
      RemovalRequest(
        roots: [node(.kit, "k"), node(.skill, "gx")],
        unlink: [edge(node(.persona, "gp"), "allowedSkillIds", node(.skill, "gx"))]
      )
    )

    #expect(plan.blockers.isEmpty)
    #expect(plan.hardStops == [RemovalHardStop(session: node(.session, "gs"), kind: .unresolvedContract)])
  }
}

// MARK: - Fixtures

private struct Library {
  var personas: [Persona] = []
  var kits: [Kit] = []
  var directives: [Directive] = []
  var skills: [Skill] = []
  var sessions: [SessionFile] = []
  /// Nodes not listed here are project-scope.
  var scopes: [ReferenceNode: RemovalScope] = [:]
  var shadowed: [ReferenceNode: RemovalScope] = [:]
  var withoutProvenance: Set<ReferenceNode> = []
  var extraPaths: [ReferenceNode: [String]] = [:]

  var registry: Registry {
    Registry(
      personasById: Dictionary(uniqueKeysWithValues: personas.map { ($0.id, $0) }),
      kitsById: Dictionary(uniqueKeysWithValues: kits.map { ($0.id, $0) }),
      directivesById: Dictionary(uniqueKeysWithValues: directives.map { ($0.id, $0) }),
      skillsById: Dictionary(uniqueKeysWithValues: skills.map { ($0.id, $0) })
    )
  }

  var provenance: [ReferenceNode: RemovalProvenance] {
    let nodes =
      personas.map { node(.persona, $0.id) } + kits.map { node(.kit, $0.id) }
      + directives.map { node(.directive, $0.id) } + skills.map { node(.skill, $0.id) }
      + sessions.map { node(.session, $0.id) }

    var result: [ReferenceNode: RemovalProvenance] = [:]
    for node in nodes where !withoutProvenance.contains(node) {
      result[node] = RemovalProvenance(
        scope: scopes[node] ?? .project,
        shadowedScope: shadowed[node],
        paths: [path(for: node)] + (extraPaths[node] ?? [])
      )
    }
    return result
  }

  func plan(_ request: RemovalRequest, sessions order: [SessionFile]? = nil) -> RemovalPlan {
    RemovalPlanner.plan(request, registry: registry, sessions: order ?? sessions, provenance: provenance)
  }

  private func path(for node: ReferenceNode) -> String {
    switch node.type {
    case .session: return "Sessions/\(node.id).session.json"
    case .persona: return "Packs/personas/\(node.id).persona.json"
    case .kit: return "Packs/kits/\(node.id).kit.json"
    case .directive: return "Packs/directives/\(node.id).directive.json"
    case .skill: return "Packs/skills/\(node.id).skill.json"
    }
  }
}

private func node(_ type: ReferenceEntityType, _ id: String) -> ReferenceNode {
  ReferenceNode(type: type, id: id)
}

private func edge(_ from: ReferenceNode, _ field: String, _ to: ReferenceNode) -> ReferenceEdge {
  ReferenceEdge(from: from, to: to, field: field)
}

private func item(_ type: ReferenceEntityType, _ id: String, _ reason: RemovalReason) -> RemovalItem {
  RemovalItem(node: node(type, id), reason: reason)
}

private func persona(
  _ id: String,
  kits: [String] = [],
  allowed: [String] = [],
  forbidden: [String] = [],
  forbiddenCapabilities: [String]? = nil
) -> Persona {
  Persona(
    id: id,
    version: "1.0",
    name: id,
    summary: "",
    responsibilities: [],
    values: [],
    nonGoals: [],
    defaultKitIds: kits,
    allowedSkillIds: allowed,
    forbiddenSkillIds: forbidden,
    forbiddenCapabilities: forbiddenCapabilities
  )
}

private func kit(_ id: String, skills: [String] = []) -> Kit {
  Kit(id: id, version: "1.0", name: id, summary: "", skillIds: skills)
}

private func directive(_ id: String, requires: [String] = [], workstream sessions: [String] = []) -> Directive {
  Directive(
    id: id,
    version: "1.0",
    title: id,
    goal: "",
    steps: [],
    acceptanceCriteria: [],
    verification: [],
    requiresSkillIds: requires,
    workstream: sessions.first.map { entry in
      Directive.Workstream(
        id: "\(id)-workstream",
        phase: "phase-0",
        entrySessionId: entry,
        requiredCloseoutSessionId: nil,
        nodes: sessions.enumerated().map { Directive.Workstream.Node(sessionId: $1, phase: "phase-\($0)") },
        edges: []
      )
    }
  )
}

private func skill(_ id: String, grounding: Bool = false, capabilities: [String]? = nil) -> Skill {
  Skill(
    id: id,
    version: "1.0",
    name: id,
    description: "",
    capabilities: capabilities,
    triggerRules: grounding ? [SkillTriggerRule(pathGlobs: ["**/*.md"], skillTags: nil)] : nil
  )
}

private func session(
  _ id: String,
  persona: String,
  directive: String,
  overrides: [String]? = nil
) -> SessionFile {
  SessionFile(id: id, personaId: persona, directiveId: directive, kitOverrides: overrides)
}
