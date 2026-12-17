import ContextCore
import Foundation
import MCP

/// Supported prompt names exposed by the PersonaKit MCP server.
enum MCPPromptName: String, CaseIterable {
  case sessionExport = "personakit.session.export"
  case sessionGraph = "personakit.session.graph"

  var description: String {
    switch self {
    case .sessionExport:
      return "Assemble a resolved PersonaKit contract into Markdown handoff context."
    case .sessionGraph:
      return "Print a readable dependency graph for a session."
    }
  }

  var arguments: [Prompt.Argument] {
    switch self {
    case .sessionExport:
      return [
        .init(name: "sessionId", description: "Optional session id"),
        .init(name: "personaId", description: "Persona id"),
        .init(name: "directiveId", description: "Directive id"),
        .init(name: "kits", description: "Comma-separated kit ids"),
        .init(name: "targetPaths", description: "Comma-separated target file paths"),
        .init(name: "skillTags", description: "Comma-separated skill tags"),
      ]
    case .sessionGraph:
      return [
        .init(name: "sessionId", description: "Optional session id"),
        .init(name: "personaId", description: "Persona id"),
        .init(name: "directiveId", description: "Directive id"),
        .init(name: "kits", description: "Comma-separated kit ids"),
      ]
    }
  }
}

/// Parsed and normalized prompt input arguments.
struct MCPPromptArguments: Equatable {
  let selection: MCPSessionSelection
  let targetPaths: [String]
  let skillTags: [String]

  var sessionId: String? {
    selection.sessionId
  }

  var personaId: String? {
    selection.personaId
  }

  var directiveId: String? {
    selection.directiveId
  }

  var kitOverrides: [String] {
    selection.kitOverrides
  }
}

/// Prompt argument parsing failures returned as MCP invalid-params errors.
enum MCPPromptArgumentError: Error, LocalizedError, Equatable {
  case missing(String)
  case invalidType(String)
  case invalidValue(String, String)

  init(_ error: MCPSessionSelectionError) {
    switch error {
    case .missing(let name):
      self = .missing(name)
    case .invalidValue(let name, let message):
      self = .invalidValue(name, message)
    }
  }

  var errorDescription: String? {
    switch self {
    case .missing(let name):
      return "Missing required argument: \(name)"
    case .invalidType(let name):
      return "Invalid argument type for \(name); expected string."
    case .invalidValue(let name, let message):
      return "Invalid value for \(name): \(message)"
    }
  }
}

/// The text a prompt returns when a host asks for it with placeholders instead of values.
///
/// OpenCode 1.19 calls `prompts/get` once at startup with a positional placeholder (`$1`, `$2`, …) in every
/// argument, keeps the text as a command template, and substitutes what the user types when the command runs. It
/// never asks again with real values. Such a request names no real session, so it gets instructions to call the
/// matching read-only tool, and the substituted values reach that tool.
enum MCPPromptPlaceholderTemplate {
  /// The prompt arguments the tools take as arrays, which a prompt argument carries comma-separated.
  private static let listArguments: Set<String> = ["kits", "targetPaths", "skillTags"]

  /// The request's placeholders in `prompt`'s declaration order, or nil unless there is at least one argument, every
  /// argument is one `prompt` declares, and every value is exactly `$<digits>`.
  static func placeholders(
    in arguments: [String: Value]?,
    for prompt: MCPPromptName
  ) -> [(name: String, placeholder: String)]? {
    guard let arguments, !arguments.isEmpty else {
      return nil
    }

    let declared = prompt.arguments.map(\.name)

    guard arguments.keys.allSatisfy(declared.contains),
      arguments.values.allSatisfy({ $0.stringValue.map(isPlaceholder) ?? false })
    else {
      return nil
    }

    return declared.compactMap { name in
      arguments[name]?.stringValue.map { (name: name, placeholder: $0) }
    }
  }

  /// The instructions for `prompt`, with one line per placeholder in the order given.
  static func text(for prompt: MCPPromptName, placeholders: [(name: String, placeholder: String)]) -> String {
    let tool: MCPToolName =
      switch prompt {
      case .sessionExport: .export
      case .sessionGraph: .graph
      }
    let lists = placeholders.map(\.name).filter(listArguments.contains)
    let argumentsLine =
      lists.isEmpty
      ? "Arguments. Leave out any that are blank:"
      : "Arguments. Leave out any that are blank, and pass \(series(lists)) as "
        + (lists.count == 1 ? "an array" : "arrays") + " split on commas:"

    let lines =
      [
        "Call the PersonaKit MCP tool `\(tool.rawValue)` (your host may prefix its name with the MCP server's "
          + "name) and use its output as this prompt's content.",
        "",
        argumentsLine,
      ]
      + placeholders.map { "- \($0.name): \($0.placeholder)" }
      + [
        "",
        "Pass either sessionId, or personaId and directiveId with optional kits, but not both.",
      ]

    return lines.joined(separator: "\n")
  }

  /// `a`, `a and b`, or `a, b, and c`.
  private static func series(_ items: [String]) -> String {
    guard let last = items.last, items.count > 1 else {
      return items.first ?? ""
    }

    return items.count == 2 ? "\(items[0]) and \(last)" : items.dropLast().joined(separator: ", ") + ", and \(last)"
  }

  /// Compares scalars, not characters, so a digit carrying a combining mark is not a digit.
  private static func isPlaceholder(_ text: String) -> Bool {
    let scalars = text.unicodeScalars

    return scalars.count > 1 && scalars.first == "$" && scalars.dropFirst().allSatisfy { ("0"..."9").contains($0) }
  }
}

/// Decoder for `GetPrompt` argument payloads.
enum MCPPromptArgumentParser {
  /// Parses required persona/directive values and optional kit overrides.
  static func parse(_ arguments: [String: Value]?) throws -> MCPPromptArguments {
    let sessionId = try parseOptionalString(arguments, name: "sessionId")
    let personaId = try parseOptionalString(arguments, name: "personaId")
    let directiveId = try parseOptionalString(arguments, name: "directiveId")
    let kitOverrides = try parseKitOverrides(arguments?["kits"])
    let targetPaths = try parseCSV(arguments?["targetPaths"], fieldName: "targetPaths")
    let skillTags = try parseCSV(
      arguments?["skillTags"],
      fieldName: "skillTags"
    )

    let selection: MCPSessionSelection

    do {
      selection = try MCPSessionSelection.validate(
        sessionId: sessionId,
        personaId: personaId,
        directiveId: directiveId,
        kitOverrides: kitOverrides
      )
    } catch let error as MCPSessionSelectionError {
      throw MCPPromptArgumentError(error)
    }

    return MCPPromptArguments(
      selection: selection,
      targetPaths: targetPaths,
      skillTags: skillTags
    )
  }

  private static func parseOptionalString(_ arguments: [String: Value]?, name: String) throws -> String? {
    guard let value = arguments?[name] else {
      return nil
    }

    guard let stringValue = value.stringValue else {
      throw MCPPromptArgumentError.invalidType(name)
    }

    let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

    return trimmed.isEmpty ? nil : trimmed
  }

  private static func parseKitOverrides(_ value: Value?) throws -> [String] {
    try parseCSV(value, fieldName: "kits")
  }

  private static func parseCSV(_ value: Value?, fieldName: String) throws -> [String] {
    guard let value else {
      return []
    }

    guard let stringValue = value.stringValue else {
      throw MCPPromptArgumentError.invalidType(fieldName)
    }

    return
      stringValue
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }
}

/// MCP prompt handler service for export and graph prompts.
struct MCPPromptService: Sendable {
  let scopes: ScopeSet

  /// Returns prompt definitions in deterministic name order.
  func listPrompts() -> [Prompt] {
    return MCPPromptName.allCases
      .sorted { $0.rawValue < $1.rawValue }
      .map { prompt in
        Prompt(
          name: prompt.rawValue,
          description: prompt.description,
          arguments: prompt.arguments
        )
      }
  }

  /// Resolves and executes a prompt by name using validated prompt arguments.
  func getPrompt(
    name: String,
    arguments: [String: Value]?
  ) throws -> GetPrompt.Result {
    guard let prompt = MCPPromptName(rawValue: name) else {
      throw MCPError.invalidParams("Unknown prompt name: \(name)")
    }

    if let placeholders = MCPPromptPlaceholderTemplate.placeholders(in: arguments, for: prompt) {
      let text = MCPPromptPlaceholderTemplate.text(for: prompt, placeholders: placeholders)
      return GetPrompt.Result(description: nil, messages: [.user(.text(text: text))])
    }

    let input: MCPPromptArguments

    do {
      input = try MCPPromptArgumentParser.parse(arguments)
    } catch let error as MCPPromptArgumentError {
      throw MCPError.invalidParams(error.localizedDescription)
    }

    let output: String

    switch prompt {
    case .sessionExport:
      output = try exportPrompt(input: input)
    case .sessionGraph:
      output = try graphPrompt(input: input)
    }

    let message: Prompt.Message = .user(.text(text: output))

    return GetPrompt.Result(description: nil, messages: [message])
  }

  private func exportPrompt(input: MCPPromptArguments) throws -> String {
    do {
      let sessionInput = try MCPInternalSupport.resolveSessionInput(
        scopes: scopes,
        selection: input.selection
      )

      return try MCPInternalSupport.exportOutput(
        scopes: scopes,
        personaId: sessionInput.personaId,
        directiveId: sessionInput.directiveId,
        kitOverrides: sessionInput.kitOverrides,
        sessionId: sessionInput.sessionId,
        targetPaths: input.targetPaths,
        skillTags: input.skillTags
      )
    } catch let error as ExportError {
      throw MCPError.invalidParams(MCPInternalSupport.formatExportError(error))
    }
  }

  private func graphPrompt(input: MCPPromptArguments) throws -> String {
    do {
      let sessionInput = try MCPInternalSupport.resolveSessionInput(
        scopes: scopes,
        selection: input.selection
      )

      return try MCPInternalSupport.graphOutput(
        scopes: scopes,
        personaId: sessionInput.personaId,
        directiveId: sessionInput.directiveId,
        kitOverrides: sessionInput.kitOverrides
      )
    } catch let error as RegistryLoadError {
      throw MCPError.invalidParams(MCPInternalSupport.formatRegistryErrors(error.errors))
    } catch let error as ResolverResolutionError {
      throw MCPError.invalidParams(MCPInternalSupport.formatResolutionErrors(error.errors))
    }
  }
}
