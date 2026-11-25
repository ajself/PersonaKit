import ContextCore
import ContextWorkspaceCore
import Foundation
import StudioFoundation
import Testing

/// The removal library loader on a temp-dir project plus a temp-dir global scope.
struct WorkspaceRemovalLibraryLoaderTests {
  @Test
  func sessionsRegistryAndProvenanceComeFromTheSameScopes() throws {
    let workspace = try RemovalTestWorkspace()
    defer { workspace.remove() }

    // The global scope repeats the demo library and adds a session of its own.
    let globalScopeURL = workspace.rootURL.appendingPathComponent("Global/.personakit", isDirectory: true)
    try FileManager.default.createDirectory(
      at: globalScopeURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(at: workspace.projectScopeURL, to: globalScopeURL)
    try FileManager.default.removeItem(at: globalScopeURL.appendingPathComponent("Sessions/pair-dev.session.json"))
    try FileManager.default.moveItem(
      at: globalScopeURL.appendingPathComponent("Sessions/solo-dev.session.json"),
      to: globalScopeURL.appendingPathComponent("Sessions/global-dev.session.json")
    )
    try Data(#"{"id":"global-dev","personaId":"solo-developer","directiveId":"small-cli-change"}"#.utf8)
      .write(to: globalScopeURL.appendingPathComponent("Sessions/global-dev.session.json"))
    try FileManager.default.removeItem(at: globalScopeURL.appendingPathComponent("Packs/kits/cli-guardrails.kit.json"))
    try Data(
      #"{"id":"global-kit","version":"1.0","name":"Global Kit","summary":"Only in the global scope."}"#.utf8
    )
    .write(to: globalScopeURL.appendingPathComponent("Packs/kits/global-kit.kit.json"))
    // The project persona shadows this one, so it only needs to load.
    try Data(
      #"""
      {"id":"solo-developer","version":"1.0","name":"Global Solo","summary":"","responsibilities":[],"values":[],
      "nonGoals":[],"defaultKitIds":["global-kit"],"allowedSkillIds":[],"forbiddenSkillIds":[]}
      """#.utf8
    )
    .write(to: globalScopeURL.appendingPathComponent("Packs/personas/solo-developer.persona.json"))

    let loader = WorkspaceRemovalLibraryLoader(
      globalScopeProvider: WorkspaceGlobalScopeProvider(initialURL: globalScopeURL, fallback: { nil })
    )
    let library = try loader.load(workspaceURL: workspace.workspaceURL)

    #expect(
      library.scopes
        == ScopeSet(projectScopeURL: workspace.projectScopeURL, globalScopeURL: globalScopeURL)
    )
    #expect(library.sessions.map(\.id) == ["global-dev", "pair-dev", "solo-dev"])
    #expect(library.registry.kitsById.keys.sorted() == ["cli-guardrails", "global-kit"])

    #expect(
      library.provenance[ReferenceNode(type: .session, id: "global-dev")]
        == RemovalProvenance(scope: .global, paths: ["Sessions/global-dev.session.json"])
    )
    #expect(
      library.provenance[ReferenceNode(type: .session, id: "pair-dev")]
        == RemovalProvenance(scope: .project, paths: ["Sessions/pair-dev.session.json"])
    )
    #expect(
      library.provenance[ReferenceNode(type: .persona, id: "solo-developer")]
        == RemovalProvenance(
          scope: .project,
          shadowedScope: .global,
          paths: ["Packs/personas/solo-developer.persona.json"]
        )
    )
    #expect(
      library.provenance[ReferenceNode(type: .kit, id: "global-kit")]
        == RemovalProvenance(scope: .global, paths: ["Packs/kits/global-kit.kit.json"])
    )
    #expect(
      library.provenance[ReferenceNode(type: .skill, id: "contract-boundaries")]
        == RemovalProvenance(
          scope: .project,
          shadowedScope: .global,
          paths: ["Packs/skills/contract-boundaries.skill.json", "Packs/skills/contract-boundaries.md"]
        )
    )
  }

  @Test
  func aWorkspaceWithoutAPersonaKitFolderThrows() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RemovalLoaderEmpty-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let loader = WorkspaceRemovalLibraryLoader(
      globalScopeProvider: WorkspaceGlobalScopeProvider(initialURL: nil, fallback: { nil })
    )

    #expect(throws: (any Error).self) {
      try loader.load(workspaceURL: rootURL)
    }
  }
}
