import SwiftUI

public struct StudioAppCommands: Commands {
  let workspaceStore: WorkspaceStore
  @FocusedValue(\.studioWindowActions) private var focusedWindow
  @FocusedValue(\.studioSessionRemoval) private var sessionRemoval

  public init(workspaceStore: WorkspaceStore) {
    self.workspaceStore = workspaceStore
  }

  public var body: some Commands {
    InspectorCommands()

    CommandGroup(after: .newItem) {
      Button("Open Workspace…") {
        workspaceStore.openWorkspacePickerAndRecordRecent()
      }
      .keyboardShortcut("o", modifiers: [.command])

      Button("Validate Workspace") {
        workspaceStore.validateWorkspaceAndShowResults(in: focusedWindow)
      }
      .disabled(workspaceStore.workspaceURL == nil)
    }

    CommandGroup(after: .pasteboard) {
      // Only the focused Sessions list publishes the command; anywhere else ⌘⌫ stays with the focused view.
      Button(sessionRemoval?.title ?? SessionsActionState.removeTitle(count: 1)) {
        sessionRemoval?.perform()
      }
      .keyboardShortcut(.delete, modifiers: [.command])
      .disabled(sessionRemoval?.isEnabled != true)
    }

    CommandGroup(after: .appInfo) {
      Button("Set Up Agents…") {
        workspaceStore.presentAgentSetup(in: focusedWindow)
      }
    }
  }
}
