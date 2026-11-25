import ContextCore
import CryptoKit
import Foundation

/// The library a removal is applied against, loaded by the caller just before applying.
public struct WorkspaceRemovalLibrary: Sendable {
  public let registry: Registry
  public let sessions: [SessionFile]
  public let provenance: [ReferenceNode: RemovalProvenance]
  public let scopes: ScopeSet

  public init(
    registry: Registry,
    sessions: [SessionFile],
    provenance: [ReferenceNode: RemovalProvenance],
    scopes: ScopeSet
  ) {
    self.registry = registry
    self.sessions = sessions
    self.provenance = provenance
    self.scopes = scopes
  }
}

/// What an applied removal moved and rewrote, so it can be undone.
public struct RemovalReceipt: Equatable, Sendable {
  public struct TrashedFile: Equatable, Sendable {
    public let originalURL: URL
    public let trashURL: URL

    public init(originalURL: URL, trashURL: URL) {
      self.originalURL = originalURL
      self.trashURL = trashURL
    }
  }

  public struct EditedFile: Equatable, Sendable {
    public let url: URL
    public let originalData: Data
    public let writtenData: Data

    public init(url: URL, originalData: Data, writtenData: Data) {
      self.url = url
      self.originalData = originalData
      self.writtenData = writtenData
    }
  }

  /// Sorted by original path.
  public let trashed: [TrashedFile]
  /// Sorted by path.
  public let edited: [EditedFile]

  public init(trashed: [TrashedFile], edited: [EditedFile]) {
    self.trashed = trashed
    self.edited = edited
  }
}

/// Why a restore can't proceed. A restore with any conflict moves nothing.
public enum RemovalRestoreConflict: Equatable, Sendable {
  /// Something now exists where a trashed file used to be.
  case originalLocationOccupied(URL)
  /// The trashed file is no longer in the Trash.
  case trashedFileMissing(URL)
  /// An edited file no longer holds the bytes apply wrote.
  case editedFileChanged(URL)
}

public enum WorkspaceRemovalError: LocalizedError, Equatable {
  /// Re-planning against the current library gave a different plan than the one reviewed.
  case planChanged(current: RemovalPlan)
  /// The reviewed plan has blockers, hard stops, conflicts, or rejected inputs.
  case planNotApplicable
  /// A removed or edited node has no provenance, so its files are unknown.
  case missingProvenance([ReferenceNode])
  /// The plan names a file in a scope the library didn't load.
  case missingScopeRoot(RemovalScope)
  /// The files the plan depends on changed since it was reviewed.
  case fingerprintMismatch(expected: String, actual: String)
  /// A file the plan trashes or edits isn't there.
  case missingFile(URL)
  /// An edited file couldn't be rewritten, or its new contents don't validate.
  case invalidEdit(URL, String)
  /// A step failed partway; everything that moved was put back unless `rollbackFailures` says otherwise.
  case applyFailed(String, rollbackFailures: [String])
  case restoreConflicts([RemovalRestoreConflict])
  /// A step failed partway; everything restored was undone unless `rollbackFailures` says otherwise.
  case restoreFailed(String, rollbackFailures: [String])

  public var errorDescription: String? {
    switch self {
    case .planChanged:
      return "The library changed since this removal was reviewed. Review it again."
    case .planNotApplicable:
      return "This removal can't be applied: it has blockers, hard stops, conflicts, or rejected inputs."
    case .missingProvenance(let nodes):
      return "No file location is known for \(nodes.map { "\($0.type.rawValue) \($0.id)" }.joined(separator: ", "))."
    case .missingScopeRoot(let scope):
      return "The \(scope.rawValue) library isn't loaded."
    case .fingerprintMismatch:
      return "Files this removal depends on changed since it was reviewed. Review it again."
    case .missingFile(let url):
      return "\(url.path(percentEncoded: false)) is missing."
    case .invalidEdit(let url, let message):
      return "Can't rewrite \(url.path(percentEncoded: false)): \(message)"
    case .applyFailed(let message, let rollbackFailures):
      return "Removal failed: \(message)" + Self.rollbackSuffix(rollbackFailures)
    case .restoreConflicts(let conflicts):
      return "Can't undo the removal: \(conflicts.count) file(s) changed since it was applied."
    case .restoreFailed(let message, let rollbackFailures):
      return "Undo failed: \(message)" + Self.rollbackSuffix(rollbackFailures)
    }
  }

  private static func rollbackSuffix(_ failures: [String]) -> String {
    failures.isEmpty
      ? " Nothing was changed."
      : " Some changes couldn't be put back: \(failures.joined(separator: "; "))"
  }
}

/// Applies and undoes reviewed removal plans.
public protocol WorkspaceRemoving: Sendable {
  /// A content hash of the files `plan.dependencies` names.
  func fingerprint(of plan: RemovalPlan, scopes: ScopeSet) throws -> String

  /// Re-plans `request` against `library`, and applies it only if that plan equals `reviewedPlan`, is applicable,
  /// and its files still hash to `expectedFingerprint`.
  func apply(
    _ request: RemovalRequest,
    reviewedPlan: RemovalPlan,
    library: WorkspaceRemovalLibrary,
    expectedFingerprint: String
  ) throws -> RemovalReceipt

  /// Puts back everything `receipt` records, or nothing if any file changed since.
  func restore(_ receipt: RemovalReceipt) throws
}

/// Filesystem-backed removal. All or nothing: a failure partway puts back what already moved.
public struct WorkspaceRemover: WorkspaceRemoving, Sendable {
  private let dependencies: WorkspaceRemovalDependencies

  public init(dependencies: WorkspaceRemovalDependencies = .live()) {
    self.dependencies = dependencies
  }

  // MARK: - Fingerprint

  /// SHA-256 over every dependency in sorted order, each fed in as scope, path, a present/absent marker, and for a
  /// present file its byte length and bytes. Lowercase hex.
  public func fingerprint(of plan: RemovalPlan, scopes: ScopeSet) throws -> String {
    try hashDependencies(of: plan, scopes: scopes).fingerprint
  }

  /// The fingerprint, plus the bytes it hashed keyed by path (absent files have no entry), so apply edits exactly
  /// what it checked.
  private func hashDependencies(
    of plan: RemovalPlan,
    scopes: ScopeSet
  ) throws -> (fingerprint: String, contents: [String: Data]) {
    var hasher = SHA256()
    var contents: [String: Data] = [:]

    for dependency in plan.dependencies.sorted() {
      let url = try fileURL(scope: dependency.scope, path: dependency.path, scopes: scopes)
      hasher.updateLengthPrefixed(Data(dependency.scope.rawValue.utf8))
      hasher.updateLengthPrefixed(Data(dependency.path.utf8))

      if dependencies.fileExists(url) {
        let data = try dependencies.readData(url)
        hasher.update(data: Data([1]))
        hasher.updateLengthPrefixed(data)
        contents[url.path] = data
      } else {
        hasher.update(data: Data([0]))
      }
    }

    return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), contents)
  }

  // MARK: - Apply

  public func apply(
    _ request: RemovalRequest,
    reviewedPlan: RemovalPlan,
    library: WorkspaceRemovalLibrary,
    expectedFingerprint: String
  ) throws -> RemovalReceipt {
    let plan = RemovalPlanner.plan(
      request,
      registry: library.registry,
      sessions: library.sessions,
      provenance: library.provenance
    )
    guard plan == reviewedPlan else {
      throw WorkspaceRemovalError.planChanged(current: plan)
    }
    guard plan.isApplicable else {
      throw WorkspaceRemovalError.planNotApplicable
    }

    // The planner turns an unlink whose source is removed into a warning, so every unlink source here is kept.
    let removedNodes = plan.removals.map(\.node)
    let dropsBySource = Dictionary(grouping: plan.unlinks.map(\.edge), by: \.from)
    let editedNodes = dropsBySource.keys.sorted()

    let missing = (removedNodes + editedNodes).filter { library.provenance[$0] == nil }
    guard missing.isEmpty else {
      throw WorkspaceRemovalError.missingProvenance(missing.sorted())
    }

    let (actual, contents) = try hashDependencies(of: plan, scopes: library.scopes)
    guard actual == expectedFingerprint else {
      throw WorkspaceRemovalError.fingerprintMismatch(expected: expectedFingerprint, actual: actual)
    }

    let trashURLs = try sortedUniqueURLs(removedNodes, library: library)
    for url in trashURLs where !dependencies.fileExists(url) {
      throw WorkspaceRemovalError.missingFile(url)
    }

    var edits: [RemovalReceipt.EditedFile] = []
    for node in editedNodes {
      let drops = Dictionary(grouping: dropsBySource[node] ?? [], by: \.field).mapValues { Set($0.map(\.to.id)) }
      for url in try sortedUniqueURLs([node], library: library) {
        // An unlink source is a referrer of its removed target, so the fingerprint read its bytes.
        guard let original = contents[url.path] else {
          throw WorkspaceRemovalError.missingFile(url)
        }
        let written = try editedData(original, type: node.type, drops: drops, url: url)
        try validate(written, type: node.type, url: url)
        edits.append(RemovalReceipt.EditedFile(url: url, originalData: original, writtenData: written))
      }
    }
    edits.sort { $0.url.path < $1.url.path }

    var trashed: [RemovalReceipt.TrashedFile] = []
    var written: [RemovalReceipt.EditedFile] = []
    do {
      for url in trashURLs {
        trashed.append(RemovalReceipt.TrashedFile(originalURL: url, trashURL: try dependencies.trashItem(url)))
      }
      for edit in edits {
        try dependencies.writeData(edit.writtenData, edit.url)
        written.append(edit)
      }
    } catch {
      var failures: [String] = []
      for edit in written.reversed() {
        attempt(&failures) { try dependencies.writeData(edit.originalData, edit.url) }
      }
      for file in trashed.reversed() {
        attempt(&failures) { try dependencies.moveItem(file.trashURL, file.originalURL) }
      }
      throw WorkspaceRemovalError.applyFailed(error.localizedDescription, rollbackFailures: failures)
    }

    return RemovalReceipt(trashed: trashed, edited: edits)
  }

  // MARK: - Restore

  public func restore(_ receipt: RemovalReceipt) throws {
    var conflicts: [(path: String, rank: Int, conflict: RemovalRestoreConflict)] = []
    for file in receipt.trashed {
      if dependencies.fileExists(file.originalURL) {
        conflicts.append((file.originalURL.path, 0, .originalLocationOccupied(file.originalURL)))
      }
      if !dependencies.fileExists(file.trashURL) {
        conflicts.append((file.originalURL.path, 1, .trashedFileMissing(file.trashURL)))
      }
    }
    for file in receipt.edited {
      let current = dependencies.fileExists(file.url) ? try? dependencies.readData(file.url) : nil
      if current != file.writtenData {
        conflicts.append((file.url.path, 2, .editedFileChanged(file.url)))
      }
    }
    guard conflicts.isEmpty else {
      let sorted = conflicts.sorted { ($0.path, $0.rank) < ($1.path, $1.rank) }
      throw WorkspaceRemovalError.restoreConflicts(sorted.map(\.conflict))
    }

    var moved: [RemovalReceipt.TrashedFile] = []
    var restored: [RemovalReceipt.EditedFile] = []
    do {
      for file in receipt.trashed {
        try dependencies.moveItem(file.trashURL, file.originalURL)
        moved.append(file)
      }
      for file in receipt.edited {
        try dependencies.writeData(file.originalData, file.url)
        restored.append(file)
      }
    } catch {
      var failures: [String] = []
      for file in restored.reversed() {
        attempt(&failures) { try dependencies.writeData(file.writtenData, file.url) }
      }
      for file in moved.reversed() {
        attempt(&failures) { try dependencies.moveItem(file.originalURL, file.trashURL) }
      }
      throw WorkspaceRemovalError.restoreFailed(error.localizedDescription, rollbackFailures: failures)
    }
  }

  // MARK: - Helpers

  private func fileURL(scope: RemovalScope, path: String, scopes: ScopeSet) throws -> URL {
    guard let root = WorkspaceRemovalProvenance.rootURL(for: scope, scopes: scopes) else {
      throw WorkspaceRemovalError.missingScopeRoot(scope)
    }
    return root.appendingPathComponent(path)
  }

  private func sortedUniqueURLs(_ nodes: [ReferenceNode], library: WorkspaceRemovalLibrary) throws -> [URL] {
    var urls: [String: URL] = [:]
    for node in nodes {
      guard let provenance = library.provenance[node] else { continue }
      for path in provenance.paths {
        let url = try fileURL(scope: provenance.scope, path: path, scopes: library.scopes)
        urls[url.path] = url
      }
    }
    return urls.keys.sorted().compactMap { urls[$0] }
  }

  /// Drops the unlinked ids from each field and keeps every other key. A required list left empty stays as `[]`;
  /// an optional one (`kit.skillIds`, `session.kitOverrides`) loses its key, as `saveSession` writes it.
  /// Re-encoded pretty-printed with sorted keys, so hand formatting isn't preserved.
  private func editedData(
    _ data: Data,
    type: ReferenceEntityType,
    drops: [String: Set<String>],
    url: URL
  ) throws -> Data {
    guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      throw WorkspaceRemovalError.invalidEdit(url, "it isn't a JSON object.")
    }

    for field in drops.keys.sorted() {
      let ids = drops[field] ?? []
      guard let list = object[field] as? [String] else {
        throw WorkspaceRemovalError.invalidEdit(url, "\(field) isn't a list of ids.")
      }
      for id in ids.sorted() where !list.contains(id) {
        throw WorkspaceRemovalError.invalidEdit(url, "\(field) doesn't list \(id).")
      }

      let kept = list.filter { !ids.contains($0) }
      if kept.isEmpty, Self.optionalListFields.contains(OptionalListField(type: type, field: field)) {
        object.removeValue(forKey: field)
      } else {
        object[field] = kept
      }
    }

    do {
      return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    } catch {
      throw WorkspaceRemovalError.invalidEdit(url, error.localizedDescription)
    }
  }

  /// Schema-validates persona, kit, directive, and skill JSON. Sessions have no schema, so a session must decode.
  private func validate(_ data: Data, type: ReferenceEntityType, url: URL) throws {
    do {
      switch type {
      case .persona: try WorkspaceEntityJSONSchemaValidator().validate(jsonData: data, entityType: .persona)
      case .kit: try WorkspaceEntityJSONSchemaValidator().validate(jsonData: data, entityType: .kit)
      case .directive: try WorkspaceEntityJSONSchemaValidator().validate(jsonData: data, entityType: .directive)
      case .skill: try WorkspaceEntityJSONSchemaValidator().validate(jsonData: data, entityType: .skill)
      case .session: _ = try JSONDecoder().decode(SessionFile.self, from: data)
      }
    } catch {
      throw WorkspaceRemovalError.invalidEdit(url, error.localizedDescription)
    }
  }

  private func attempt(_ failures: inout [String], _ step: () throws -> Void) {
    do {
      try step()
    } catch {
      failures.append(error.localizedDescription)
    }
  }

  private struct OptionalListField: Hashable {
    let type: ReferenceEntityType
    let field: String
  }

  private static let optionalListFields: Set<OptionalListField> = [
    OptionalListField(type: .kit, field: "skillIds"),
    OptionalListField(type: .session, field: "kitOverrides"),
  ]
}

/// Injectable filesystem hooks for removal.
public struct WorkspaceRemovalDependencies: Sendable {
  public let readData: @Sendable (URL) throws -> Data
  /// Replaces a file's bytes. The live version writes through a symlink rather than replacing it.
  public let writeData: @Sendable (Data, URL) throws -> Void
  public let fileExists: @Sendable (URL) -> Bool
  /// Moves the item at the first URL to the second.
  public let moveItem: @Sendable (URL, URL) throws -> Void
  /// Moves the item to the Trash and returns where it landed.
  public let trashItem: @Sendable (URL) throws -> URL

  public init(
    readData: @escaping @Sendable (URL) throws -> Data,
    writeData: @escaping @Sendable (Data, URL) throws -> Void,
    fileExists: @escaping @Sendable (URL) -> Bool,
    moveItem: @escaping @Sendable (URL, URL) throws -> Void,
    trashItem: @escaping @Sendable (URL) throws -> URL
  ) {
    self.readData = readData
    self.writeData = writeData
    self.fileExists = fileExists
    self.moveItem = moveItem
    self.trashItem = trashItem
  }

  public static func live() -> WorkspaceRemovalDependencies {
    WorkspaceRemovalDependencies(
      readData: { url in
        try Data(contentsOf: url)
      },
      writeData: { data, url in
        // Write through a symlinked entity file so the link and the file it points at stay one file.
        try data.write(to: url.resolvingSymlinksInPath(), options: [.atomic])
      },
      fileExists: { url in
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
      },
      moveItem: { source, destination in
        try FileManager.default.moveItem(at: source, to: destination)
      },
      trashItem: { url in
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        guard let resultingURL = resultingURL as URL? else {
          throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path(percentEncoded: false)])
        }
        return resultingURL
      }
    )
  }
}

extension SHA256 {
  /// Feeds the byte count as a big-endian `UInt64`, then the bytes, so adjacent fields can't run together.
  fileprivate mutating func updateLengthPrefixed(_ data: Data) {
    withUnsafeBytes(of: UInt64(data.count).bigEndian) { update(bufferPointer: $0) }
    update(data: data)
  }
}
