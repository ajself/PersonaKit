import ContextWorkspaceCore
import Foundation
import Testing

@testable import ContextCore

/// Coverage for slice 2 of removal: the provenance adapter, plan fingerprinting, and apply/restore against an
/// in-memory filesystem.
struct WorkspaceRemoverTests {
  // MARK: - Provenance

  @Test
  func provenanceReportsAProjectItemWithItsRootRelativePath() {
    var fixture = Fixture()
    fixture.personas = [persona("p")]
    fixture.directives = [directive("d")]
    fixture.sessions = [session("s", persona: "p", directive: "d")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)

    let provenance = fixture.provenance(fs)

    #expect(
      provenance[node(.persona, "p")]
        == RemovalProvenance(scope: .project, paths: ["Packs/personas/p.persona.json"])
    )
    #expect(
      provenance[node(.session, "s")]
        == RemovalProvenance(scope: .project, paths: ["Sessions/s.session.json"])
    )
  }

  @Test
  func provenanceReportsAGlobalItem() {
    var fixture = Fixture()
    fixture.kits = [kit("k")]
    fixture.scopes = [node(.kit, "k"): .global]
    let fs = FakeFileSystem()
    fixture.install(into: fs)

    #expect(
      fixture.provenance(fs)[node(.kit, "k")]
        == RemovalProvenance(scope: .global, paths: ["Packs/kits/k.kit.json"])
    )
  }

  @Test
  func provenanceReportsTheScopeAProjectItemShadows() {
    var fixture = Fixture()
    fixture.directives = [directive("d")]
    fixture.shadowing = [node(.directive, "d")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)

    #expect(
      fixture.provenance(fs)[node(.directive, "d")]
        == RemovalProvenance(scope: .project, shadowedScope: .global, paths: ["Packs/directives/d.directive.json"])
    )
  }

  @Test
  func provenanceTakesTheShadowedScopeFromTheShadowedFileAndDropsAnItemOutsideItsRoot() {
    let snapshot = WorkspaceSnapshot(
      sessions: [
        WorkspaceSessionListItem(
          id: "s",
          personaId: "p",
          directiveId: "d",
          fileURL: Fixture.projectRoot.appendingPathComponent("Sessions/s.session.json"),
          sourceScope: .project,
          shadowedScope: .project,
          shadowedFileURL: Fixture.globalRoot.appendingPathComponent("Sessions/s.session.json")
        )
      ],
      personas: [
        WorkspaceListItem(
          id: "stray",
          displayName: "stray",
          fileURL: URL(fileURLWithPath: "/Elsewhere/Packs/personas/stray.persona.json"),
          sourceScope: .project
        )
      ],
      directives: [],
      kits: [],
      skills: []
    )

    let provenance = WorkspaceRemovalProvenance.build(
      snapshot: snapshot,
      scopes: Fixture.scopeSet,
      fileExists: { _ in false }
    )

    #expect(
      provenance == [
        node(.session, "s"): RemovalProvenance(
          scope: .project,
          shadowedScope: .global,
          paths: ["Sessions/s.session.json"]
        )
      ]
    )
  }

  @Test
  func provenanceIncludesASkillBodyInTheSkillsOwnScope() {
    var fixture = Fixture()
    fixture.skills = [skill("sk")]
    fixture.bodies = [node(.skill, "sk")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)

    #expect(
      fixture.provenance(fs)[node(.skill, "sk")]
        == RemovalProvenance(scope: .project, paths: ["Packs/skills/sk.skill.json", "Packs/skills/sk.md"])
    )
  }

  @Test
  func provenanceLeavesOutASkillBodyThatExistsOnlyInTheOtherScope() {
    var fixture = Fixture()
    fixture.skills = [skill("sk")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    fs.put(Data("# global body".utf8), at: Fixture.globalRoot.appendingPathComponent("Packs/skills/sk.md"))

    #expect(
      fixture.provenance(fs)[node(.skill, "sk")]
        == RemovalProvenance(scope: .project, paths: ["Packs/skills/sk.skill.json"])
    )
  }

  @Test
  func provenanceResolvesAPathUnderASymlinkedRoot() throws {
    let fileManager = FileManager.default
    let base = fileManager.temporaryDirectory.appendingPathComponent("WorkspaceRemoverTests-\(#line)-\(getpid())")
    try? fileManager.removeItem(at: base)
    defer { try? fileManager.removeItem(at: base) }

    let real = base.appendingPathComponent("real")
    let link = base.appendingPathComponent("link")
    let personaURL = real.appendingPathComponent("Packs/personas/p.persona.json")
    try fileManager.createDirectory(at: personaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: personaURL)
    try fileManager.createSymbolicLink(at: link, withDestinationURL: real)

    let snapshot = WorkspaceSnapshot(
      sessions: [],
      personas: [WorkspaceListItem(id: "p", displayName: "p", fileURL: personaURL, sourceScope: .project)],
      directives: [],
      kits: [],
      skills: []
    )

    let provenance = WorkspaceRemovalProvenance.build(
      snapshot: snapshot,
      scopes: ScopeSet(projectScopeURL: link, globalScopeURL: nil),
      fileExists: { _ in false }
    )

    #expect(
      provenance[node(.persona, "p")]
        == RemovalProvenance(scope: .project, paths: ["Packs/personas/p.persona.json"])
    )
  }

  @Test
  func theLiveWriteGoesThroughASymlinkAndKeepsTheLink() throws {
    let fileManager = FileManager.default
    let base = fileManager.temporaryDirectory.appendingPathComponent("WorkspaceRemoverTests-\(#line)-\(getpid())")
    try? fileManager.removeItem(at: base)
    defer { try? fileManager.removeItem(at: base) }

    let target = base.appendingPathComponent("dotfiles/p.persona.json")
    let link = base.appendingPathComponent("library/p.persona.json")
    try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fileManager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: target)
    try fileManager.createSymbolicLink(at: link, withDestinationURL: target)

    try WorkspaceRemovalDependencies.live().writeData(Data("new".utf8), link)

    #expect(try fileManager.destinationOfSymbolicLink(atPath: link.path) == target.path)
    #expect(try Data(contentsOf: target) == Data("new".utf8))
  }

  // MARK: - Fingerprint

  @Test
  func theFingerprintIsStableAcrossRunsAndDependencyOrder() throws {
    let fs = FakeFileSystem()
    fs.put(Data("a".utf8), at: Fixture.projectRoot.appendingPathComponent("Packs/kits/a.kit.json"))
    fs.put(Data("b".utf8), at: Fixture.globalRoot.appendingPathComponent("Packs/kits/b.kit.json"))
    let dependencies = [
      RemovalFileReference(scope: .project, path: "Packs/kits/a.kit.json"),
      RemovalFileReference(scope: .global, path: "Packs/kits/b.kit.json"),
      RemovalFileReference(scope: .project, path: "Packs/kits/missing.kit.json"),
    ]
    let remover = WorkspaceRemover(dependencies: fs.dependencies)

    let first = try remover.fingerprint(of: plan(dependencies: dependencies), scopes: Fixture.scopeSet)
    let again = try remover.fingerprint(of: plan(dependencies: dependencies), scopes: Fixture.scopeSet)
    let reordered = try remover.fingerprint(of: plan(dependencies: dependencies.reversed()), scopes: Fixture.scopeSet)

    #expect(first == again)
    #expect(first == reordered)
    #expect(first.count == 64)
    #expect(first.allSatisfy { "0123456789abcdef".contains($0) })
  }

  @Test
  func theFingerprintChangesWhenADependencyChangesOrVanishes() throws {
    let fs = FakeFileSystem()
    let kitURL = Fixture.projectRoot.appendingPathComponent("Packs/kits/a.kit.json")
    fs.put(Data("a".utf8), at: kitURL)
    let reviewed = plan(dependencies: [RemovalFileReference(scope: .project, path: "Packs/kits/a.kit.json")])
    let remover = WorkspaceRemover(dependencies: fs.dependencies)

    let original = try remover.fingerprint(of: reviewed, scopes: Fixture.scopeSet)
    fs.put(Data("A".utf8), at: kitURL)
    let changed = try remover.fingerprint(of: reviewed, scopes: Fixture.scopeSet)
    fs.delete(kitURL)
    let vanished = try remover.fingerprint(of: reviewed, scopes: Fixture.scopeSet)

    #expect(Set([original, changed, vanished]).count == 3)
  }

  @Test
  func theFingerprintIgnoresFilesOutsideThePlansDependencies() throws {
    let fs = FakeFileSystem()
    fs.put(Data("a".utf8), at: Fixture.projectRoot.appendingPathComponent("Packs/kits/a.kit.json"))
    let reviewed = plan(dependencies: [RemovalFileReference(scope: .project, path: "Packs/kits/a.kit.json")])
    let remover = WorkspaceRemover(dependencies: fs.dependencies)

    let original = try remover.fingerprint(of: reviewed, scopes: Fixture.scopeSet)
    fs.put(Data("b".utf8), at: Fixture.projectRoot.appendingPathComponent("Packs/kits/b.kit.json"))

    #expect(try remover.fingerprint(of: reviewed, scopes: Fixture.scopeSet) == original)
  }

  @Test
  func anAbsentFileFingerprintsDifferentlyFromAnEmptyOne() throws {
    let fs = FakeFileSystem()
    let kitURL = Fixture.projectRoot.appendingPathComponent("Packs/kits/a.kit.json")
    let reviewed = plan(dependencies: [RemovalFileReference(scope: .project, path: "Packs/kits/a.kit.json")])
    let remover = WorkspaceRemover(dependencies: fs.dependencies)

    let absent = try remover.fingerprint(of: reviewed, scopes: Fixture.scopeSet)
    fs.put(Data(), at: kitURL)
    let empty = try remover.fingerprint(of: reviewed, scopes: Fixture.scopeSet)

    #expect(absent != empty)
  }

  // MARK: - Apply refusals

  @Test
  func applyRefusesANonApplicablePlan() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p", kits: ["k"])]
    fixture.kits = [kit("k")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let request = RemovalRequest(roots: [node(.kit, "k")])
    let review = try fixture.review(request, fs: fs)
    #expect(!review.plan.isApplicable)
    let before = fs.state

    #expect(throws: WorkspaceRemovalError.planNotApplicable) {
      try review.apply(with: fixture.library(fs), fs: fs)
    }
    #expect(fs.state == before)
  }

  @Test
  func applyRefusesAStaleFingerprint() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p")]
    fixture.directives = [directive("d")]
    fixture.sessions = [session("s", persona: "p", directive: "d")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let review = try fixture.review(RemovalRequest(roots: [node(.session, "s")]), fs: fs)
    fs.put(Data("{\"edited\": true}".utf8), at: fixture.url(for: node(.directive, "d")))
    let before = fs.state

    #expect {
      try review.apply(with: fixture.library(fs), fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.fingerprintMismatch(let expected, _) = error else { return false }
      return expected == review.fingerprint
    }
    #expect(fs.state == before)
  }

  @Test
  /// The planner rejects a removed node without provenance, so the re-plan refuses before apply's own guard can.
  func applyRefusesWhenTheLibraryLacksProvenanceForARemovedNode() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p")]
    fixture.directives = [directive("d")]
    fixture.sessions = [session("s", persona: "p", directive: "d")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let review = try fixture.review(RemovalRequest(roots: [node(.session, "s")]), fs: fs)
    var library = fixture.library(fs)
    library = WorkspaceRemovalLibrary(
      registry: library.registry,
      sessions: library.sessions,
      provenance: library.provenance.filter { $0.key != node(.directive, "d") },
      scopes: library.scopes
    )
    let before = fs.state

    #expect {
      try review.apply(with: library, fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.planChanged(let current) = error else { return false }
      return current.rejections.contains(.missingProvenance(node(.directive, "d")))
    }
    #expect(fs.state == before)
  }

  @Test
  func applyRefusesWhenASessionAddedAfterPlanningNamesARemovedPersona() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p")]
    fixture.directives = [directive("gd")]
    fixture.scopes = [node(.directive, "gd"): .global]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let review = try fixture.review(RemovalRequest(roots: [node(.persona, "p")]), fs: fs)
    #expect(review.plan.isApplicable)

    fixture.sessions = [session("gs", persona: "p", directive: "gd")]
    fixture.scopes[node(.session, "gs")] = .global
    fixture.install(into: fs)
    let before = fs.state

    #expect {
      try review.apply(with: fixture.library(fs), fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.planChanged(let current) = error else { return false }
      return current.blockers.map(\.referrer) == [node(.session, "gs")]
    }
    #expect(fs.state == before)
  }

  @Test
  func applyRefusesWhenAKeptDirectiveNowRequiresTheUnlinkedSkill() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p", allowed: ["K"])]
    fixture.directives = [directive("d")]
    fixture.skills = [skill("K")]
    fixture.sessions = [session("s", persona: "p", directive: "d")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let allowedEdge = edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))
    let review = try fixture.review(RemovalRequest(roots: [node(.skill, "K")], unlink: [allowedEdge]), fs: fs)
    #expect(review.plan.isApplicable)

    fixture.directives = [directive("d", requires: ["K"])]
    fixture.install(into: fs)
    let before = fs.state

    #expect {
      try review.apply(with: fixture.library(fs), fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.planChanged(let current) = error else { return false }
      return current.hardStops == [
        RemovalHardStop(session: node(.session, "s"), kind: .unauthorizedRequiredSkills(["K"]))
      ]
    }
    #expect(fs.state == before)
  }

  // MARK: - Apply

  @Test
  func applyTrashesEveryPathOfARemovedNodeIncludingASkillBody() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p")]
    fixture.directives = [directive("d1", requires: ["x1"]), directive("d2")]
    fixture.skills = [skill("x1")]
    fixture.sessions = [session("s1", persona: "p", directive: "d1"), session("s2", persona: "p", directive: "d2")]
    fixture.bodies = [node(.skill, "x1")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let before = fs.state
    let review = try fixture.review(RemovalRequest(roots: [node(.session, "s1")]), fs: fs)

    let receipt = try review.apply(with: fixture.library(fs), fs: fs)

    let removedURLs = [
      fixture.url(for: node(.session, "s1")),
      fixture.url(for: node(.directive, "d1")),
      fixture.url(for: node(.skill, "x1")),
      fixture.bodyURL(for: "x1"),
    ]
    #expect(Set(receipt.trashed.map(\.originalURL)) == Set(removedURLs))
    #expect(receipt.edited.isEmpty)
    for url in removedURLs {
      #expect(!fs.fileExists(url))
    }
    #expect(fs.state.files.count == before.files.count - removedURLs.count)
    #expect(fs.state.trash.count == removedURLs.count)
  }

  @Test
  func applyDropsOnlyTheUnlinkedIdAndKeepsUnknownKeys() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p", allowed: ["a", "K"])]
    fixture.kits = [kit("kk", skills: ["K", "L"])]
    fixture.skills = [skill("a"), skill("K"), skill("L")]
    fixture.extraKeys = [node(.persona, "p"): ["x-note": "keep me"]]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let personaURL = fixture.url(for: node(.persona, "p"))
    let kitURL = fixture.url(for: node(.kit, "kk"))
    let originalPersona = try jsonObject(fs.data(at: personaURL))
    let originalKit = try jsonObject(fs.data(at: kitURL))
    let review = try fixture.review(
      RemovalRequest(
        roots: [node(.skill, "K")],
        unlink: [
          edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K")),
          edge(node(.kit, "kk"), "skillIds", node(.skill, "K")),
        ]
      ),
      fs: fs
    )

    _ = try review.apply(with: fixture.library(fs), fs: fs)

    var expectedPersona = originalPersona
    expectedPersona["allowedSkillIds"] = ["a"]
    var expectedKit = originalKit
    expectedKit["skillIds"] = ["L"]
    let writtenPersona = try fs.data(at: personaURL)
    #expect(try NSDictionary(dictionary: jsonObject(writtenPersona)).isEqual(to: expectedPersona))
    #expect(try NSDictionary(dictionary: jsonObject(fs.data(at: kitURL))).isEqual(to: expectedKit))
    #expect(try writtenPersona == prettySorted(expectedPersona))
    #expect(!fs.fileExists(fixture.url(for: node(.skill, "K"))))
  }

  @Test
  func applyDropsAnEmptiedKitOverridesKeyAndEmptiesDefaultKitIds() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p", kits: ["k"])]
    fixture.kits = [kit("k")]
    fixture.directives = [directive("d")]
    fixture.sessions = [session("s", persona: "p", directive: "d", overrides: ["k"])]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let review = try fixture.review(
      RemovalRequest(
        roots: [node(.kit, "k")],
        unlink: [
          edge(node(.persona, "p"), "defaultKitIds", node(.kit, "k")),
          edge(node(.session, "s"), "kitOverrides", node(.kit, "k")),
        ]
      ),
      fs: fs
    )
    #expect(review.plan.isApplicable)

    _ = try review.apply(with: fixture.library(fs), fs: fs)

    let sessionJSON = try jsonObject(fs.data(at: fixture.url(for: node(.session, "s"))))
    let personaJSON = try jsonObject(fs.data(at: fixture.url(for: node(.persona, "p"))))
    #expect(sessionJSON["kitOverrides"] == nil)
    #expect(sessionJSON["personaId"] as? String == "p")
    #expect(personaJSON["defaultKitIds"] as? [String] == [])
  }

  @Test
  func applyEditsAGlobalScopeSource() throws {
    var fixture = Fixture()
    fixture.personas = [persona("gp", allowed: ["gx", "gy"])]
    fixture.skills = [skill("gx"), skill("gy")]
    fixture.scopes = [node(.persona, "gp"): .global, node(.skill, "gx"): .global, node(.skill, "gy"): .global]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let review = try fixture.review(
      RemovalRequest(
        roots: [node(.skill, "gx")],
        unlink: [edge(node(.persona, "gp"), "allowedSkillIds", node(.skill, "gx"))]
      ),
      fs: fs
    )

    let receipt = try review.apply(with: fixture.library(fs), fs: fs)

    let personaURL = Fixture.globalRoot.appendingPathComponent("Packs/personas/gp.persona.json")
    #expect(receipt.edited.map(\.url) == [personaURL])
    #expect(try jsonObject(fs.data(at: personaURL))["allowedSkillIds"] as? [String] == ["gy"])
    #expect(
      receipt.trashed.map(\.originalURL) == [Fixture.globalRoot.appendingPathComponent("Packs/skills/gx.skill.json")]
    )
  }

  @Test
  func applyWritesACompleteReceipt() throws {
    var fixture = Fixture()
    fixture.personas = [persona("p", allowed: ["K"])]
    fixture.directives = [directive("d")]
    fixture.skills = [skill("K")]
    fixture.sessions = [session("s", persona: "p", directive: "d")]
    fixture.bodies = [node(.skill, "K")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let personaURL = fixture.url(for: node(.persona, "p"))
    let originalPersona = try fs.data(at: personaURL)
    let review = try fixture.review(
      RemovalRequest(
        roots: [node(.skill, "K")],
        unlink: [edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K"))]
      ),
      fs: fs
    )
    let originalBodies = [
      fixture.url(for: node(.skill, "K")): try fs.data(at: fixture.url(for: node(.skill, "K"))),
      fixture.bodyURL(for: "K"): try fs.data(at: fixture.bodyURL(for: "K")),
    ]

    let receipt = try review.apply(with: fixture.library(fs), fs: fs)

    #expect(receipt.trashed.map(\.originalURL) == [fixture.bodyURL(for: "K"), fixture.url(for: node(.skill, "K"))])
    for trashed in receipt.trashed {
      #expect(fs.trashData(at: trashed.trashURL) == originalBodies[trashed.originalURL])
    }
    #expect(
      receipt.edited == [
        RemovalReceipt.EditedFile(
          url: personaURL,
          originalData: originalPersona,
          writtenData: try fs.data(at: personaURL)
        )
      ]
    )
    #expect(receipt.edited.first?.writtenData != originalPersona)
  }

  // MARK: - Rollback

  @Test
  func aFailedTrashPutsEverythingBack() throws {
    let (fixture, fs, review) = try rollbackScenario()
    let before = fs.state
    fs.failTrashCall = 3

    #expect {
      try review.apply(with: fixture.library(fs), fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.applyFailed(_, let rollbackFailures) = error else { return false }
      return rollbackFailures.isEmpty
    }
    #expect(fs.state == before)
  }

  @Test
  func aFailedEditedWritePutsEverythingBack() throws {
    let (fixture, fs, review) = try rollbackScenario()
    let before = fs.state
    fs.failWriteURL = fixture.url(for: node(.persona, "p"))

    #expect {
      try review.apply(with: fixture.library(fs), fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.applyFailed(_, let rollbackFailures) = error else { return false }
      return rollbackFailures.isEmpty
    }
    #expect(fs.state == before)
  }

  // MARK: - Restore

  @Test
  func restoreRoundTripsAFullApply() throws {
    let (fixture, fs, review) = try rollbackScenario()
    let before = fs.state

    let receipt = try review.apply(with: fixture.library(fs), fs: fs)
    #expect(fs.state != before)
    #expect(try jsonObject(fs.data(at: fixture.url(for: node(.kit, "kk"))))["skillIds"] == nil)
    try WorkspaceRemover(dependencies: fs.dependencies).restore(receipt)

    #expect(fs.state == before)
  }

  @Test
  func restoreRefusesAndReportsEveryConflictWithoutMovingAnything() throws {
    let (fixture, fs, review) = try rollbackScenario()
    let receipt = try review.apply(with: fixture.library(fs), fs: fs)
    let reoccupied = fixture.url(for: node(.directive, "d1"))
    let changed = fixture.url(for: node(.persona, "p"))
    fs.put(Data("{}".utf8), at: reoccupied)
    fs.put(Data("{\"changed\": true}".utf8), at: changed)
    let before = fs.state

    #expect(
      throws: WorkspaceRemovalError.restoreConflicts([
        .originalLocationOccupied(reoccupied),
        .editedFileChanged(changed),
      ])
    ) {
      try WorkspaceRemover(dependencies: fs.dependencies).restore(receipt)
    }
    #expect(fs.state == before)
  }

  @Test
  func applyRefusesAnEditWhoseFileNoLongerListsTheUnlinkedId() throws {
    let (fixture, fs, _) = try rollbackScenario()
    let personaURL = fixture.url(for: node(.persona, "p"))
    var personaJSON = try jsonObject(fs.data(at: personaURL))
    personaJSON["allowedSkillIds"] = []
    fs.put(try prettySorted(personaJSON), at: personaURL)
    let review = try fixture.review(rollbackRequest, fs: fs)
    let before = fs.state

    #expect {
      try review.apply(with: fixture.library(fs), fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.invalidEdit(let url, _) = error else { return false }
      return url == personaURL
    }
    #expect(fs.state == before)
  }

  @Test
  func applyRefusesAnEditThatFailsItsSchema() throws {
    let (fixture, fs, _) = try rollbackScenario()
    let kitURL = fixture.url(for: node(.kit, "kk"))
    var kitJSON = try jsonObject(fs.data(at: kitURL))
    kitJSON.removeValue(forKey: "summary")
    fs.put(try prettySorted(kitJSON), at: kitURL)
    let review = try fixture.review(rollbackRequest, fs: fs)
    let before = fs.state

    #expect {
      try review.apply(with: fixture.library(fs), fs: fs)
    } throws: { error in
      guard case WorkspaceRemovalError.invalidEdit(let url, _) = error else { return false }
      return url == kitURL
    }
    #expect(fs.state == before)
  }

  @Test
  func applyRefusesWhenAFileToTrashIsMissing() throws {
    let (fixture, fs, _) = try rollbackScenario()
    let directiveURL = fixture.url(for: node(.directive, "d1"))
    fs.delete(directiveURL)
    let review = try fixture.review(rollbackRequest, fs: fs)
    let before = fs.state

    #expect(throws: WorkspaceRemovalError.missingFile(directiveURL)) {
      try review.apply(with: fixture.library(fs), fs: fs)
    }
    #expect(fs.state == before)
  }

  @Test
  func restoreRefusesWhenATrashedFileLeftTheTrash() throws {
    let (fixture, fs, review) = try rollbackScenario()
    let receipt = try review.apply(with: fixture.library(fs), fs: fs)
    let emptied = try #require(receipt.trashed.first)
    fs.emptyTrash(at: emptied.trashURL)
    let before = fs.state

    #expect(throws: WorkspaceRemovalError.restoreConflicts([.trashedFileMissing(emptied.trashURL)])) {
      try WorkspaceRemover(dependencies: fs.dependencies).restore(receipt)
    }
    #expect(fs.state == before)
  }

  @Test
  func aFailedRestoreUndoesWhatItPutBack() throws {
    let (fixture, fs, review) = try rollbackScenario()
    let receipt = try review.apply(with: fixture.library(fs), fs: fs)
    let applied = fs.state
    fs.failMoveCall = 3

    #expect {
      try WorkspaceRemover(dependencies: fs.dependencies).restore(receipt)
    } throws: { error in
      guard case WorkspaceRemovalError.restoreFailed(_, let rollbackFailures) = error else { return false }
      return rollbackFailures.isEmpty
    }
    #expect(fs.state == applied)
  }

  private let rollbackRequest = RemovalRequest(
    roots: [node(.session, "s1"), node(.skill, "K")],
    unlink: [
      edge(node(.persona, "p"), "allowedSkillIds", node(.skill, "K")),
      edge(node(.kit, "kk"), "skillIds", node(.skill, "K")),
    ]
  )

  /// Removes `s1` (and `d1`, `x1` with its body) and the skill `K`, unlinking `K` from the kept persona and kit.
  private func rollbackScenario() throws -> (Fixture, FakeFileSystem, Review) {
    var fixture = Fixture()
    fixture.personas = [persona("p", kits: ["kk"], allowed: ["K"])]
    fixture.kits = [kit("kk", skills: ["K"])]
    fixture.directives = [directive("d1", requires: ["x1"]), directive("d2")]
    fixture.skills = [skill("K"), skill("x1")]
    fixture.sessions = [session("s1", persona: "p", directive: "d1"), session("s2", persona: "p", directive: "d2")]
    fixture.bodies = [node(.skill, "x1")]
    let fs = FakeFileSystem()
    fixture.install(into: fs)
    let review = try fixture.review(rollbackRequest, fs: fs)
    #expect(review.plan.isApplicable)
    #expect(review.plan.removals.count == 4)
    return (fixture, fs, review)
  }
}

// MARK: - Fixtures

/// A plan reviewed against the library as it stood, with the fingerprint taken then.
private struct Review {
  let request: RemovalRequest
  let plan: RemovalPlan
  let fingerprint: String

  func apply(with library: WorkspaceRemovalLibrary, fs: FakeFileSystem) throws -> RemovalReceipt {
    try WorkspaceRemover(dependencies: fs.dependencies).apply(
      request,
      reviewedPlan: plan,
      library: library,
      expectedFingerprint: fingerprint
    )
  }
}

private struct Fixture {
  static let projectRoot = URL(fileURLWithPath: "/Work/.personakit")
  static let globalRoot = URL(fileURLWithPath: "/Home/.personakit")
  static let scopeSet = ScopeSet(projectScopeURL: projectRoot, globalScopeURL: globalRoot)

  var personas: [Persona] = []
  var kits: [Kit] = []
  var directives: [Directive] = []
  var skills: [Skill] = []
  var sessions: [SessionFile] = []
  /// Nodes not listed here are project-scope.
  var scopes: [ReferenceNode: RemovalScope] = [:]
  /// Project nodes that shadow a same-id global file.
  var shadowing: Set<ReferenceNode> = []
  /// Skills with a body file beside their JSON.
  var bodies: Set<ReferenceNode> = []
  var extraKeys: [ReferenceNode: [String: String]] = [:]

  func scope(of node: ReferenceNode) -> RemovalScope {
    scopes[node] ?? .project
  }

  func root(_ scope: RemovalScope) -> URL {
    scope == .project ? Self.projectRoot : Self.globalRoot
  }

  func url(for node: ReferenceNode, in scope: RemovalScope? = nil) -> URL {
    root(scope ?? self.scope(of: node)).appendingPathComponent(relativePath(for: node))
  }

  func bodyURL(for skillID: String) -> URL {
    url(for: ReferenceNode(type: .skill, id: skillID)).deletingLastPathComponent()
      .appendingPathComponent("\(skillID).md")
  }

  /// Writes every entity's JSON (and listed bodies) into `fs`, replacing what was there.
  func install(into fs: FakeFileSystem) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    func write<Entity: Encodable>(_ entity: Entity, _ node: ReferenceNode) {
      var object = (try? JSONSerialization.jsonObject(with: encoder.encode(entity))) as? [String: Any] ?? [:]
      for (key, value) in extraKeys[node] ?? [:] {
        object[key] = value
      }
      let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
      fs.put(data, at: url(for: node))
      if shadowing.contains(node) {
        fs.put(data, at: url(for: node, in: .global))
      }
      if bodies.contains(node) {
        fs.put(Data("# \(node.id) body".utf8), at: bodyURL(for: node.id))
      }
    }
    for persona in personas { write(persona, ReferenceNode(type: .persona, id: persona.id)) }
    for kit in kits { write(kit, ReferenceNode(type: .kit, id: kit.id)) }
    for directive in directives { write(directive, ReferenceNode(type: .directive, id: directive.id)) }
    for skill in skills { write(skill, ReferenceNode(type: .skill, id: skill.id)) }
    for session in sessions { write(session, ReferenceNode(type: .session, id: session.id)) }
  }

  var registry: Registry {
    Registry(
      personasById: Dictionary(uniqueKeysWithValues: personas.map { ($0.id, $0) }),
      kitsById: Dictionary(uniqueKeysWithValues: kits.map { ($0.id, $0) }),
      directivesById: Dictionary(uniqueKeysWithValues: directives.map { ($0.id, $0) }),
      skillsById: Dictionary(uniqueKeysWithValues: skills.map { ($0.id, $0) })
    )
  }

  var snapshot: WorkspaceSnapshot {
    func items(_ type: ReferenceEntityType, _ ids: [String]) -> [WorkspaceListItem] {
      ids.map { id in
        let node = ReferenceNode(type: type, id: id)
        let shadows = shadowing.contains(node)
        return WorkspaceListItem(
          id: id,
          displayName: id,
          fileURL: url(for: node),
          sourceScope: workspaceScope(scope(of: node)),
          shadowedScope: shadows ? .global : nil,
          shadowedFileURL: shadows ? url(for: node, in: .global) : nil
        )
      }
    }
    return WorkspaceSnapshot(
      sessions: sessions.map { session in
        let node = ReferenceNode(type: .session, id: session.id)
        return WorkspaceSessionListItem(
          id: session.id,
          personaId: session.personaId,
          directiveId: session.directiveId,
          fileURL: url(for: node),
          sourceScope: workspaceScope(scope(of: node))
        )
      },
      personas: items(.persona, personas.map(\.id)),
      directives: items(.directive, directives.map(\.id)),
      kits: items(.kit, kits.map(\.id)),
      skills: items(.skill, skills.map(\.id))
    )
  }

  func provenance(_ fs: FakeFileSystem) -> [ReferenceNode: RemovalProvenance] {
    WorkspaceRemovalProvenance.build(snapshot: snapshot, scopes: Self.scopeSet, fileExists: fs.fileExists)
  }

  func library(_ fs: FakeFileSystem) -> WorkspaceRemovalLibrary {
    WorkspaceRemovalLibrary(registry: registry, sessions: sessions, provenance: provenance(fs), scopes: Self.scopeSet)
  }

  func review(_ request: RemovalRequest, fs: FakeFileSystem) throws -> Review {
    let library = library(fs)
    let plan = RemovalPlanner.plan(
      request,
      registry: library.registry,
      sessions: library.sessions,
      provenance: library.provenance
    )
    let fingerprint = try WorkspaceRemover(dependencies: fs.dependencies).fingerprint(of: plan, scopes: Self.scopeSet)
    return Review(request: request, plan: plan, fingerprint: fingerprint)
  }

  private func workspaceScope(_ scope: RemovalScope) -> WorkspaceSourceScope {
    scope == .project ? .project : .global
  }

  private func relativePath(for node: ReferenceNode) -> String {
    switch node.type {
    case .session: return "Sessions/\(node.id).session.json"
    case .persona: return "Packs/personas/\(node.id).persona.json"
    case .kit: return "Packs/kits/\(node.id).kit.json"
    case .directive: return "Packs/directives/\(node.id).directive.json"
    case .skill: return "Packs/skills/\(node.id).skill.json"
    }
  }
}

/// An in-memory filesystem with a Trash and injectable failures.
private final class FakeFileSystem: @unchecked Sendable {
  struct State: Equatable {
    var files: [String: Data]
    var trash: [String: Data]
  }

  private let lock = NSLock()
  private var files: [String: Data] = [:]
  private var trash: [String: Data] = [:]
  private var trashCalls = 0
  /// The 1-based trash call that fails.
  var failTrashCall: Int?
  /// A file whose next write fails.
  var failWriteURL: URL?
  /// The 1-based move call that fails.
  var failMoveCall: Int?
  private var moveCalls = 0

  var state: State {
    lock.withLock { State(files: files, trash: trash) }
  }

  func put(_ data: Data, at url: URL) {
    lock.withLock { files[key(url)] = data }
  }

  func delete(_ url: URL) {
    _ = lock.withLock { files.removeValue(forKey: key(url)) }
  }

  func fileExists(_ url: URL) -> Bool {
    lock.withLock { files[key(url)] != nil || trash[key(url)] != nil }
  }

  func data(at url: URL) throws -> Data {
    try lock.withLock {
      guard let data = files[key(url)] ?? trash[key(url)] else { throw FakeError.missing(url.path) }
      return data
    }
  }

  func emptyTrash(at url: URL) {
    _ = lock.withLock { trash.removeValue(forKey: key(url)) }
  }

  func trashData(at url: URL) -> Data? {
    lock.withLock { trash[key(url)] }
  }

  var dependencies: WorkspaceRemovalDependencies {
    WorkspaceRemovalDependencies(
      readData: { try self.data(at: $0) },
      writeData: { data, url in
        try self.lock.withLock {
          if let failing = self.failWriteURL, self.key(failing) == self.key(url) {
            self.failWriteURL = nil
            throw FakeError.injected("write \(url.path)")
          }
          self.files[self.key(url)] = data
        }
      },
      fileExists: { self.fileExists($0) },
      moveItem: { source, destination in
        try self.lock.withLock {
          self.moveCalls += 1
          if self.moveCalls == self.failMoveCall {
            throw FakeError.injected("move \(source.path)")
          }
          let from = self.key(source)
          let to = self.key(destination)
          guard self.files[to] == nil, self.trash[to] == nil else { throw FakeError.occupied(to) }
          if let data = self.trash.removeValue(forKey: from) {
            self.files[to] = data
          } else if let data = self.files.removeValue(forKey: from) {
            if to.hasPrefix("/Trash/") { self.trash[to] = data } else { self.files[to] = data }
          } else {
            throw FakeError.missing(from)
          }
        }
      },
      trashItem: { url in
        try self.lock.withLock {
          self.trashCalls += 1
          if self.trashCalls == self.failTrashCall {
            throw FakeError.injected("trash \(url.path)")
          }
          guard let data = self.files.removeValue(forKey: self.key(url)) else { throw FakeError.missing(url.path) }
          let trashURL = URL(fileURLWithPath: "/Trash/\(self.trashCalls)-\(url.lastPathComponent)")
          self.trash[trashURL.path] = data
          return trashURL
        }
      }
    )
  }

  private func key(_ url: URL) -> String {
    url.standardizedFileURL.path
  }
}

private enum FakeError: Error {
  case missing(String)
  case occupied(String)
  case injected(String)
}

private func plan(dependencies: [RemovalFileReference]) -> RemovalPlan {
  RemovalPlan(
    removals: [],
    retained: [],
    unlinks: [],
    blockers: [],
    hardStops: [],
    conflicts: [],
    warnings: [],
    rejections: [],
    affectedSessions: [],
    dependencies: dependencies
  )
}

private func jsonObject(_ data: Data) throws -> [String: Any] {
  try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
}

private func prettySorted(_ object: [String: Any]) throws -> Data {
  try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
}

private func node(_ type: ReferenceEntityType, _ id: String) -> ReferenceNode {
  ReferenceNode(type: type, id: id)
}

private func edge(_ from: ReferenceNode, _ field: String, _ to: ReferenceNode) -> ReferenceEdge {
  ReferenceEdge(from: from, to: to, field: field)
}

private func persona(_ id: String, kits: [String] = [], allowed: [String] = []) -> Persona {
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
    forbiddenSkillIds: [],
    forbiddenCapabilities: nil
  )
}

private func kit(_ id: String, skills: [String] = []) -> Kit {
  Kit(id: id, version: "1.0", name: id, summary: "", skillIds: skills)
}

private func directive(_ id: String, requires: [String] = []) -> Directive {
  Directive(
    id: id,
    version: "1.0",
    title: id,
    goal: "",
    steps: [],
    acceptanceCriteria: [],
    verification: [],
    requiresSkillIds: requires,
    workstream: nil
  )
}

private func skill(_ id: String) -> Skill {
  Skill(id: id, version: "1.0", name: id, description: "", capabilities: nil, triggerRules: nil)
}

private func session(_ id: String, persona: String, directive: String, overrides: [String]? = nil) -> SessionFile {
  SessionFile(id: id, personaId: persona, directiveId: directive, kitOverrides: overrides)
}
