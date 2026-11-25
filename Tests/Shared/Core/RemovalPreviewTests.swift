import Foundation
import Testing

@testable import ContextCore

// MARK: - Post-state

struct RemovalPostStateTests {
  @Test
  func aBlockedRootAndWhatAHeldItemReferencesStayWhileWhatOnlyGoneItemsReferenceGoes() {
    var library = Library()
    library.personas = [persona("p", kits: ["k1", "k2"])]
    library.kits = [kit("k1", skills: ["s1"]), kit("k2", skills: ["s2"])]
    library.directives = [directive("d")]
    library.skills = [skill("s1"), skill("s2")]
    library.sessions = [session("x", persona: "p", directive: "d")]
    let k1Edge = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k1"))

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k1"), node(.kit, "k2")], unlink: [k1Edge]))
    #expect(plan.blockers.map(\.node) == [node(.kit, "k2")])
    #expect(
      plan.removals.map(\.node) == [node(.kit, "k1"), node(.kit, "k2"), node(.skill, "s1"), node(.skill, "s2")]
    )

    let post = library.postState(for: plan)

    #expect(post.registry.kitsById.keys.sorted() == ["k2"])
    #expect(post.registry.skillsById.keys.sorted() == ["s2"])
    #expect(post.registry.personasById["p"]?.defaultKitIds == ["k2"])
    #expect(post.registry.directivesById.keys.sorted() == ["d"])
    #expect(post.sessions.map(\.id) == ["x"])
  }

  @Test
  func unlinksApplyAndGoneSessionsDropWhileABlockedSessionAndItsExclusiveItemsStay() {
    var library = Library()
    library.personas = [persona("p", kits: ["k3"], allowed: ["a", "b"], forbidden: ["f"])]
    library.kits = [kit("k3", skills: ["a"]), kit("k4", skills: ["b"])]
    library.directives = [
      directive("d", requires: ["a"]),
      directive("dr"),
      directive("dw"),
      directive("wd", workstream: ["w"]),
    ]
    library.skills = [skill("a"), skill("b"), skill("f")]
    library.sessions = [
      session("s", persona: "p", directive: "d", overrides: ["k3", "k4"]),
      session("only", persona: "p", directive: "d", overrides: ["k3"]),
      session("r", persona: "p", directive: "dr"),
      session("w", persona: "p", directive: "dw"),
      session("keeper", persona: "p", directive: "wd"),
    ]
    let unlinks: Set<ReferenceEdge> = [
      edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k3")),
      edge(node(.session, "s"), "kitOverrides", node(.kit, "k3")),
      edge(node(.session, "only"), "kitOverrides", node(.kit, "k3")),
      edge(node(.persona, "p"), "forbiddenSkillIds", node(.skill, "f")),
      edge(node(.kit, "k4"), "skillIds", node(.skill, "b")),
      edge(node(.directive, "d"), "requiresSkillIds", node(.skill, "a")),
      edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "a")),
    ]

    let plan = library.plan(
      RemovalRequest(
        roots: [
          node(.kit, "k3"), node(.skill, "f"), node(.skill, "a"), node(.session, "r"), node(.session, "w"),
        ],
        keep: [node(.skill, "b")],
        unlink: unlinks
      )
    )
    #expect(plan.rejections == [.unlinkTargetNotRemoved(edge(node(.kit, "k4"), "skillIds", node(.skill, "b")))])
    #expect(plan.blockers.map(\.node) == [node(.session, "w")])

    let post = library.postState(for: plan)

    #expect(post.sessions.map(\.id) == ["s", "only", "w", "keeper"])
    #expect(post.sessions.first { $0.id == "s" }?.kitOverrides == ["k4"])
    #expect(post.sessions.first { $0.id == "only" }?.kitOverrides == [])
    #expect(post.sessions.first { $0.id == "keeper" }?.kitOverrides == nil)

    let persona = post.registry.personasById["p"]
    #expect(persona?.defaultKitIds == [])
    #expect(persona?.allowedSkillIds == ["b"])
    #expect(persona?.forbiddenSkillIds == [])
    #expect(post.registry.directivesById["d"]?.requiresSkillIds == [])
    #expect(post.registry.directivesById.keys.sorted() == ["d", "dw", "wd"])
    #expect(post.registry.kitsById.keys.sorted() == ["k4"])
    #expect(post.registry.kitsById["k4"]?.skillIds == ["b"])
    #expect(post.registry.skillsById.keys.sorted() == ["b"])
  }

  @Test
  func theInitializerTakesTheRemovedBlockedAndUnlinkedSetsDirectly() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k", skills: ["sk"])]
    library.skills = [skill("sk"), skill("lone")]
    library.directives = [directive("d")]
    library.sessions = [session("gone", persona: "p", directive: "d")]

    let post = RemovalPostState(
      registry: library.registry,
      sessions: library.sessions,
      removed: [node(.kit, "k"), node(.skill, "sk"), node(.skill, "lone"), node(.session, "gone")],
      blocked: [node(.kit, "k")],
      unlinks: []
    )

    #expect(post.registry.kitsById.keys.sorted() == ["k"])
    #expect(post.registry.skillsById.keys.sorted() == ["sk"])
    #expect(post.sessions.isEmpty)
  }
}

extension RemovalPostStateTests {
  @Test
  func everythingAHeldSessionReachesThroughRemovedItemsIsHeld() {
    var library = Library()
    library.personas = [persona("pw", kits: ["kw"])]
    library.kits = [kit("kw", skills: ["sw"])]
    library.directives = [directive("dw")]
    library.skills = [skill("sw")]
    library.sessions = [session("w", persona: "pw", directive: "dw")]

    let post = RemovalPostState(
      registry: library.registry,
      sessions: library.sessions,
      removed: [
        node(.session, "w"), node(.persona, "pw"), node(.kit, "kw"), node(.directive, "dw"), node(.skill, "sw"),
      ],
      blocked: [node(.session, "w")],
      unlinks: []
    )

    #expect(post.sessions.map(\.id) == ["w"])
    #expect(post.registry.personasById.keys.sorted() == ["pw"])
    #expect(post.registry.kitsById.keys.sorted() == ["kw"])
    #expect(post.registry.directivesById.keys.sorted() == ["dw"])
    #expect(post.registry.skillsById.keys.sorted() == ["sw"])
  }
}

// MARK: - In-memory export

struct SessionExporterRegistryTests {
  @Test
  func theRegistryEntryPointMatchesTheDiskEntryPointByteForByte() throws {
    let root = try makeTempDirectory().appendingPathComponent("PersonaKit")
    try copyFixtureKit(to: root)
    let scopes = ScopeSet(projectScopeURL: root, globalScopeURL: nil)
    let registry = try Registry.load(scopes: scopes)

    let cases: [(sessionId: String?, kitOverrides: [String], targetPaths: [String], skillTags: [String])] = [
      ("senior-swiftui-engineer_apply-style", [], [], []),
      (nil, [], [], []),
      ("senior-swiftui-engineer_apply-style", ["repo-constraints"], ["Sources/App/View.swift"], ["swiftui"]),
    ]

    for testCase in cases {
      let disk = try SessionExporter.export(
        scopes: scopes,
        personaId: "senior-swiftui-engineer",
        directiveId: "apply-style",
        kitOverrides: testCase.kitOverrides,
        sessionId: testCase.sessionId,
        targetPaths: testCase.targetPaths,
        skillTags: testCase.skillTags
      )
      let inMemory = try SessionExporter.export(
        registry: registry,
        scopes: scopes,
        personaId: "senior-swiftui-engineer",
        directiveId: "apply-style",
        kitOverrides: testCase.kitOverrides,
        sessionId: testCase.sessionId,
        targetPaths: testCase.targetPaths,
        skillTags: testCase.skillTags
      )

      #expect(Data(inMemory.utf8) == Data(disk.utf8))
    }
  }

  @Test
  func theRegistryEntryPointThrowsTheGroundingSkillErrorUnwrapped() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k", skills: ["g"])]
    library.directives = [directive("d")]
    library.skills = [
      Skill(id: "g", version: "1.0", name: "g", description: "", capabilities: nil, triggerRules: [SkillTriggerRule()])
    ]

    #expect(throws: GroundingSkillResolutionError.missingBody(id: "g", expectedPath: "Packs/skills/g.md")) {
      try SessionExporter.export(
        registry: library.registry,
        scopes: ScopeSet(projectScopeURL: nil, globalScopeURL: nil),
        personaId: "p",
        directiveId: "d",
        kitOverrides: []
      )
    }
  }

  @Test
  func theRegistryEntryPointThrowsTheResolverErrorUnwrapped() {
    var library = Library()
    library.personas = [persona("p")]

    #expect(throws: ResolverResolutionError.self) {
      try SessionExporter.export(
        registry: library.registry,
        scopes: ScopeSet(projectScopeURL: nil, globalScopeURL: nil),
        personaId: "p",
        directiveId: "missing",
        kitOverrides: []
      )
    }
  }
}

// MARK: - Preview

struct RemovalPreviewTests {
  @Test
  func aKeptSessionWhosePersonaLosesAnUnlinkedDefaultKitIsChanged() throws {
    var library = Library()
    library.personas = [persona("p", kits: ["k", "k2"]), persona("q")]
    library.kits = [kit("k"), kit("k2")]
    library.directives = [directive("d"), directive("dr")]
    library.sessions = [
      session("s", persona: "p", directive: "d"),
      session("t", persona: "q", directive: "d"),
      session("r", persona: "q", directive: "dr"),
    ]
    let unlink = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k"), node(.session, "r")], unlink: [unlink]))
    #expect(plan.isApplicable)
    #expect(plan.removals.map(\.node).contains(node(.session, "r")))

    let preview = library.preview(plan)

    #expect(preview.unpreviewable.isEmpty)
    #expect(preview.changed.map(\.sessionId) == ["s"])
    let changed = try #require(preview.changed.first)
    #expect(changed.before != changed.after)
    #expect(changed.before.contains("- k (k)\n"))
    #expect(!changed.after.contains("- k (k)\n"))
    #expect(changed.after.contains("- k2 (k2)\n"))
    #expect(changed.before == library.export(session("s", persona: "p", directive: "d")))
  }

  @Test
  func aRemovedSessionABlockerHoldsIsNotPreviewedEvenWhenItsExportWouldChange() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k")]
    library.directives = [directive("d"), directive("wd", workstream: ["w"])]
    library.sessions = [session("w", persona: "p", directive: "d"), session("keeper", persona: "p", directive: "wd")]
    let unlink = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))

    let plan = library.plan(RemovalRequest(roots: [node(.session, "w"), node(.kit, "k")], unlink: [unlink]))
    #expect(plan.blockers.map(\.node) == [node(.session, "w")])
    #expect(library.postState(for: plan).sessions.map(\.id) == ["w", "keeper"])
    #expect(library.postState(for: plan).registry.kitsById.isEmpty)

    let preview = library.preview(plan)

    #expect(preview.changed.map(\.sessionId) == ["keeper"])
    #expect(preview.unpreviewable.isEmpty)
  }

  @Test
  func aKitOverrideUnlinkThePersonaDefaultsStillCoverIsAffectedButNotChanged() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k")]
    library.directives = [directive("d")]
    library.sessions = [session("s", persona: "p", directive: "d", overrides: ["k"])]
    let overrideEdge = edge(node(.session, "s"), "kitOverrides", node(.kit, "k"))

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k")], unlink: [overrideEdge]))
    #expect(plan.blockers.map(\.node) == [node(.kit, "k")])
    #expect(plan.affectedSessions == [RemovalAffectedSession(session: node(.session, "s"), edges: [overrideEdge])])

    let preview = library.preview(plan)

    #expect(preview.changed.isEmpty)
    #expect(preview.unpreviewable.isEmpty)
  }

  @Test
  func aSessionThatLosesAuthorizationForARequiredSkillIsUnpreviewableAfterAndAHardStop() throws {
    var library = Library()
    library.personas = [persona("p", allowed: ["K"])]
    library.directives = [directive("d", requires: ["K"])]
    library.skills = [skill("K")]
    library.sessions = [session("s", persona: "p", directive: "d")]
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))

    let plan = library.plan(RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge]))
    #expect(
      plan.hardStops == [RemovalHardStop(session: node(.session, "s"), kind: .unauthorizedRequiredSkills(["K"]))]
    )

    let preview = library.preview(plan)

    #expect(preview.changed.isEmpty)
    let post = library.postState(for: plan)
    let afterError = try #require(
      library.exportError(session("s", persona: "p", directive: "d"), registry: post.registry)
    )
    #expect(
      preview.unpreviewable == [
        RemovalUnpreviewableSession(
          sessionId: "s",
          reason: .noExportAfter(
            "directive d requiresSkillIds Skill is not authorized by the resolved persona contract. missingId=K"
          )
        )
      ]
    )
    #expect(
      (afterError as? ResolverResolutionError)?.errors == [
        .unauthorizedSkillId(sourceType: .directive, sourceId: "d", field: "requiresSkillIds", missingId: "K")
      ]
    )
  }

  @Test
  func aSessionThatDoesNotExportBeforeIsUnpreviewableBefore() throws {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k")]
    library.directives = [directive("d", requires: ["Y", "X"]), directive("dr")]
    library.skills = [skill("X"), skill("Y")]
    library.sessions = [session("s", persona: "p", directive: "d"), session("r", persona: "p", directive: "dr")]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "r")]))
    #expect(plan.isApplicable)

    let preview = library.preview(plan)

    let beforeError = try #require(library.exportError(session("s", persona: "p", directive: "d")))
    #expect(preview.changed.isEmpty)
    #expect(
      preview.unpreviewable == [
        RemovalUnpreviewableSession(
          sessionId: "s",
          reason: .noExportBefore(
            """
            directive d requiresSkillIds Skill is not authorized by the resolved persona contract. missingId=X
            directive d requiresSkillIds Skill is not authorized by the resolved persona contract. missingId=Y
            """
          )
        )
      ]
    )
    #expect(
      (beforeError as? ResolverResolutionError)?.errors == [
        .unauthorizedSkillId(sourceType: .directive, sourceId: "d", field: "requiresSkillIds", missingId: "X"),
        .unauthorizedSkillId(sourceType: .directive, sourceId: "d", field: "requiresSkillIds", missingId: "Y"),
      ]
    )
  }

  @Test
  func aMissingGroundingSkillBodyIsUnpreviewableWithItsMessage() {
    var library = Library()
    library.personas = [persona("p", kits: ["k"])]
    library.kits = [kit("k", skills: ["g"])]
    library.directives = [directive("d"), directive("dr")]
    library.skills = [
      Skill(id: "g", version: "1.0", name: "g", description: "", capabilities: nil, triggerRules: [SkillTriggerRule()])
    ]
    library.sessions = [session("s", persona: "p", directive: "d"), session("r", persona: "p", directive: "dr")]

    let plan = library.plan(RemovalRequest(roots: [node(.session, "r")]))
    #expect(plan.isApplicable)

    let preview = library.preview(plan)

    #expect(preview.changed.isEmpty)
    #expect(
      preview.unpreviewable == [
        RemovalUnpreviewableSession(
          sessionId: "s",
          reason: .noExportBefore("Missing grounding-skill body at Packs/skills/g.md.")
        )
      ]
    )
  }

  @Test
  func removingAShadowingItemAnOtherScopeSessionResolvesToIsApplicableButUnpreviewableAfter() throws {
    // Known limit: the revealed global kit's content isn't in the inputs, so the post-state can't resolve it.
    var library = Library()
    library.personas = [persona("gp", kits: ["k"])]
    library.kits = [kit("k")]
    library.directives = [directive("gd")]
    library.sessions = [session("gs", persona: "gp", directive: "gd")]
    library.scopes = [
      node(.persona, "gp"): .global,
      node(.directive, "gd"): .global,
      node(.session, "gs"): .global,
    ]
    library.shadowed = [node(.kit, "k"): .global]

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k")]))
    #expect(plan.isApplicable)
    #expect(plan.hardStops.isEmpty)
    #expect(plan.affectedSessions.isEmpty)

    let preview = library.preview(plan)

    let afterError = try #require(
      library.exportError(
        session("gs", persona: "gp", directive: "gd"),
        registry: library.postState(for: plan).registry
      )
    )
    #expect(preview.changed.isEmpty)
    #expect(
      preview.unpreviewable == [
        RemovalUnpreviewableSession(
          sessionId: "gs",
          reason: .noExportAfter("persona gp defaultKitIds Missing kit id. missingId=k")
        )
      ]
    )
    #expect(
      (afterError as? ResolverResolutionError)?.errors == [
        .missingKitId(sourceType: .persona, sourceId: "gp", field: "defaultKitIds", missingId: "k")
      ]
    )
  }

  @Test
  func onDuplicateSessionIdsTheFirstInInputOrderIsPreviewed() throws {
    var library = Library()
    library.personas = [persona("p", kits: ["k", "k2"])]
    library.kits = [kit("k"), kit("k2")]
    library.directives = [directive("d1"), directive("d2")]
    library.sessions = [session("s", persona: "p", directive: "d1"), session("s", persona: "p", directive: "d2")]
    let unlink = edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k"))

    let plan = library.plan(RemovalRequest(roots: [node(.kit, "k")], unlink: [unlink]))
    let preview = library.preview(plan)

    let changed = try #require(preview.changed.first)
    #expect(preview.changed.count == 1)
    #expect(changed.before.contains("Id: d1\n"))
    #expect(changed.after.contains("Id: d1\n"))

    let reversed = library.preview(plan, sessions: library.sessions.reversed())
    #expect(reversed.changed.first?.before.contains("Id: d2\n") == true)
  }

  @Test
  func permutedInputsProduceAnEqualPreview() {
    var library = Library()
    library.personas = [
      persona("p", kits: ["k", "k2"], allowed: ["K"]),
      persona("q", kits: ["k2"]),
      persona("z", kits: ["k"]),
    ]
    library.kits = [kit("k"), kit("k2", skills: ["g"])]
    library.directives = [directive("d", requires: ["K"]), directive("d2"), directive("bad", requires: ["K"])]
    library.skills = [skill("K"), skill("g", grounding: true)]
    library.sessions = [
      session("a", persona: "p", directive: "d2"),
      session("b", persona: "p", directive: "d"),
      session("c", persona: "q", directive: "bad"),
      session("e", persona: "z", directive: "d2", overrides: ["k2"]),
      session("f", persona: "q", directive: "d2"),
    ]
    let request = RemovalRequest(
      roots: [node(.kit, "k"), node(.skill, "K")],
      unlink: [
        edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k")),
        edge(node(.persona, "z"), "defaultKitIds", node(.kit, "k")),
        edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K")),
      ]
    )

    let forward = library.preview(library.plan(request))
    #expect(forward.changed.map(\.sessionId) == ["a", "e"])
    #expect(forward.unpreviewable.map(\.sessionId) == ["b", "c"])

    var permuted = library
    permuted.personas.reverse()
    permuted.kits.reverse()
    permuted.directives.reverse()
    permuted.skills.reverse()
    permuted.sessions.reverse()
    let backward = permuted.preview(permuted.plan(request))

    #expect(backward == forward)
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

  let scopeSet = ScopeSet(projectScopeURL: nil, globalScopeURL: nil)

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
    for node in nodes {
      result[node] = RemovalProvenance(
        scope: scopes[node] ?? .project,
        shadowedScope: shadowed[node],
        paths: ["\(node.type.rawValue)/\(node.id).json"]
      )
    }
    return result
  }

  func plan(_ request: RemovalRequest) -> RemovalPlan {
    RemovalPlanner.plan(request, registry: registry, sessions: sessions, provenance: provenance)
  }

  func postState(for plan: RemovalPlan) -> RemovalPostState {
    RemovalPostState(
      registry: registry,
      sessions: sessions,
      removed: Set(plan.removals.map(\.node)),
      blocked: Set(plan.blockers.map(\.node)),
      unlinks: Set(plan.unlinks.map(\.edge))
    )
  }

  func preview(_ plan: RemovalPlan, sessions order: [SessionFile]? = nil) -> RemovalPreview {
    RemovalPreview.build(plan: plan, registry: registry, sessions: order ?? sessions, scopes: scopeSet)
  }

  func export(_ session: SessionFile, registry: Registry? = nil) -> String? {
    try? SessionExporter.export(
      registry: registry ?? self.registry,
      scopes: scopeSet,
      personaId: session.personaId,
      directiveId: session.directiveId,
      kitOverrides: session.kitOverrides ?? [],
      sessionId: session.id
    )
  }

  func exportError(_ session: SessionFile, registry: Registry? = nil) -> Error? {
    do {
      _ = try SessionExporter.export(
        registry: registry ?? self.registry,
        scopes: scopeSet,
        personaId: session.personaId,
        directiveId: session.directiveId,
        kitOverrides: session.kitOverrides ?? [],
        sessionId: session.id
      )
      return nil
    } catch {
      return error
    }
  }
}

private func node(_ type: ReferenceEntityType, _ id: String) -> ReferenceNode {
  ReferenceNode(type: type, id: id)
}

private func edge(_ from: ReferenceNode, _ field: String, _ to: ReferenceNode) -> ReferenceEdge {
  ReferenceEdge(from: from, to: to, field: field)
}

private func persona(
  _ id: String,
  kits: [String] = [],
  allowed: [String] = [],
  forbidden: [String] = []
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
    forbiddenSkillIds: forbidden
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

/// Grounding skills are trigger-only (pathGlobs), so a preview with no target paths never reads a body file.
private func skill(_ id: String, grounding: Bool = false) -> Skill {
  Skill(
    id: id,
    version: "1.0",
    name: id,
    description: "",
    capabilities: nil,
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
