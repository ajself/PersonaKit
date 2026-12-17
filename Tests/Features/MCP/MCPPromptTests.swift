import ContextCore
import MCP
import Testing

@testable import ContextMCP

struct MCPPromptTests {
  @Test
  func promptListIsDeterministic() {
    let scopes = ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil)
    let service = MCPPromptService(scopes: scopes)

    let prompts = service.listPrompts()

    #expect(
      prompts.map(\.name) == [
        "personakit.session.export",
        "personakit.session.graph",
      ]
    )
  }

  @Test
  func promptArgumentsRequirePersonaId() {
    let args: [String: Value] = [
      "directiveId": .string("apply-style")
    ]

    do {
      _ = try MCPPromptArgumentParser.parse(args)
      #expect(Bool(false))
    } catch let error as MCPPromptArgumentError {
      #expect(error == .missing("personaId"))
    } catch {
      #expect(Bool(false))
    }
  }

  @Test
  func promptArgumentsParseKitOverrides() throws {
    let args: [String: Value] = [
      "personaId": .string("senior-swiftui-engineer"),
      "directiveId": .string("apply-style"),
      "kits": .string(" swift-style, repo-constraints , ,"),
    ]

    let parsed = try MCPPromptArgumentParser.parse(args)

    #expect(parsed.kitOverrides == ["swift-style", "repo-constraints"])
  }

  @Test
  func promptArgumentsRejectSessionIdMixedWithPersonaSelection() {
    let args: [String: Value] = [
      "sessionId": .string("senior-swiftui-engineer_apply-style"),
      "personaId": .string("senior-swiftui-engineer"),
      "directiveId": .string("apply-style"),
    ]

    do {
      _ = try MCPPromptArgumentParser.parse(args)
      #expect(Bool(false))
    } catch let error as MCPPromptArgumentError {
      #expect(
        error
          == .invalidValue(
            "sessionId",
            "cannot be combined with personaId, directiveId, or kits"
          )
      )
    } catch {
      #expect(Bool(false))
    }
  }

  @Test
  func promptArgumentsRejectSessionIdMixedWithKits() {
    let args: [String: Value] = [
      "sessionId": .string("senior-swiftui-engineer_apply-style"),
      "kits": .string("swift-style"),
    ]

    do {
      _ = try MCPPromptArgumentParser.parse(args)
      #expect(Bool(false))
    } catch let error as MCPPromptArgumentError {
      #expect(
        error
          == .invalidValue(
            "sessionId",
            "cannot be combined with personaId, directiveId, or kits"
          )
      )
    } catch {
      #expect(Bool(false))
    }
  }

  @Test
  func promptArgumentsRejectNonStringKits() {
    let args: [String: Value] = [
      "personaId": .string("senior-swiftui-engineer"),
      "directiveId": .string("apply-style"),
      "kits": .array([]),
    ]

    do {
      _ = try MCPPromptArgumentParser.parse(args)
      #expect(Bool(false))
    } catch let error as MCPPromptArgumentError {
      #expect(error == .invalidType("kits"))
    } catch {
      #expect(Bool(false))
    }
  }

  @Test
  func promptArgumentsParseReferenceTriggers() throws {
    let args: [String: Value] = [
      "personaId": .string("senior-swiftui-engineer"),
      "directiveId": .string("apply-style"),
      "targetPaths": .string(" Sources/FooView.swift , Views/BarView.swift "),
      "skillTags": .string(" swiftui , "),
    ]

    let parsed = try MCPPromptArgumentParser.parse(args)

    #expect(parsed.targetPaths == ["Sources/FooView.swift", "Views/BarView.swift"])
    #expect(parsed.skillTags == ["swiftui"])
  }

  @Test
  func exportPromptWithPlaceholderArgumentsReturnsToolInstructions() throws {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    let result = try service.getPrompt(
      name: "personakit.session.export",
      arguments: [
        "sessionId": .string("$1"),
        "personaId": .string("$2"),
        "directiveId": .string("$3"),
        "kits": .string("$4"),
        "targetPaths": .string("$5"),
        "skillTags": .string("$6"),
      ]
    )

    #expect(
      try promptText(result) == """
        Call the PersonaKit MCP tool `personakit_export` (your host may prefix its name with the MCP server's \
        name) and use its output as this prompt's content.

        Arguments. Leave out any that are blank, and pass kits, targetPaths, and skillTags as arrays split \
        on commas:
        - sessionId: $1
        - personaId: $2
        - directiveId: $3
        - kits: $4
        - targetPaths: $5
        - skillTags: $6

        Pass either sessionId, or personaId and directiveId with optional kits, but not both.
        """
    )
  }

  @Test
  func graphPromptWithPlaceholderArgumentsReturnsToolInstructions() throws {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    let result = try service.getPrompt(
      name: "personakit.session.graph",
      arguments: [
        "sessionId": .string("$1"),
        "personaId": .string("$2"),
        "directiveId": .string("$3"),
        "kits": .string("$4"),
      ]
    )

    #expect(
      try promptText(result) == """
        Call the PersonaKit MCP tool `personakit_graph` (your host may prefix its name with the MCP server's \
        name) and use its output as this prompt's content.

        Arguments. Leave out any that are blank, and pass kits as an array split on commas:
        - sessionId: $1
        - personaId: $2
        - directiveId: $3
        - kits: $4

        Pass either sessionId, or personaId and directiveId with optional kits, but not both.
        """
    )
  }

  @Test
  func placeholderInstructionsListOnlyTheArgumentsTheHostSent() throws {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    let result = try service.getPrompt(
      name: "personakit.session.graph",
      arguments: ["personaId": .string("$1"), "sessionId": .string("$2")]
    )

    #expect(
      try promptText(result) == """
        Call the PersonaKit MCP tool `personakit_graph` (your host may prefix its name with the MCP server's \
        name) and use its output as this prompt's content.

        Arguments. Leave out any that are blank:
        - sessionId: $2
        - personaId: $1

        Pass either sessionId, or personaId and directiveId with optional kits, but not both.
        """
    )
  }

  @Test
  func placeholderInstructionsJoinTwoListArgumentsWithAnd() throws {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    let result = try service.getPrompt(
      name: "personakit.session.export",
      arguments: ["sessionId": .string("$1"), "targetPaths": .string("$2"), "kits": .string("$3")]
    )

    #expect(
      try promptText(result) == """
        Call the PersonaKit MCP tool `personakit_export` (your host may prefix its name with the MCP server's \
        name) and use its output as this prompt's content.

        Arguments. Leave out any that are blank, and pass kits and targetPaths as arrays split on commas:
        - sessionId: $1
        - kits: $3
        - targetPaths: $2

        Pass either sessionId, or personaId and directiveId with optional kits, but not both.
        """
    )
  }

  @Test
  func placeholdersInAnArgumentThePromptDoesNotDeclareAreValidatedAsBefore() {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    #expect(throws: MCPError.invalidParams("Missing required argument: personaId")) {
      try service.getPrompt(name: "personakit.session.graph", arguments: ["targetPaths": .string("$1")])
    }
  }

  @Test
  func aPlaceholderBesideARealValueIsValidatedAsBefore() {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    #expect(
      throws: MCPError.invalidParams(
        "Invalid value for sessionId: cannot be combined with personaId, directiveId, or kits"
      )
    ) {
      try service.getPrompt(
        name: "personakit.session.export",
        arguments: ["sessionId": .string("$1"), "personaId": .string("senior-swiftui-engineer")]
      )
    }
  }

  @Test(
    arguments: [
      ([:], "Missing required argument: personaId"),
      (["kits": Value.array([.string("$1")])], "Invalid argument type for kits; expected string."),
    ] as [([String: Value], String)]
  )
  func requestsWithoutPlaceholdersGetTheirOldError(arguments: [String: Value], message: String) {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    #expect(throws: MCPError.invalidParams(message)) {
      try service.getPrompt(name: "personakit.session.export", arguments: arguments)
    }
  }

  @Test(arguments: [
    ["sessionId": Value.string("$1x")],
    ["sessionId": Value.string("$1\u{0301}")],
    ["sessionId": Value.string("$\u{0663}")],
    ["sessionId": Value.string("$")],
    ["sessionId": Value.string(" $1")],
  ])
  func argumentsThatAreNotAllPlaceholdersAreValidatedAsBefore(arguments: [String: Value]) {
    let service = MCPPromptService(scopes: ScopeSet(projectScopeURL: fixtureKitRootURL(), globalScopeURL: nil))

    #expect(throws: MCPError.self) {
      try service.getPrompt(name: "personakit.session.export", arguments: arguments)
    }
  }
}

private func promptText(_ result: GetPrompt.Result) throws -> String {
  let first = try #require(result.messages.first)
  #expect(result.messages.count == 1)
  #expect(first.role == .user)
  guard case .text(text: let text) = first.content else {
    Issue.record("Expected a text message")
    return ""
  }
  return text
}
