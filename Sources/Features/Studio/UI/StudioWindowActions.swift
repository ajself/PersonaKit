import SwiftUI

/// What a menu command can ask of one Studio window. The focused window publishes its own, so a command
/// changes that window and leaves the others alone.
@MainActor
struct StudioWindowActions {
  let navigate: @MainActor (StudioNavigationTarget) -> Void
  let presentAgentSetup: @MainActor () -> Void
}

extension FocusedValues {
  /// The focused Studio window's actions; nil while no Studio window is focused.
  @Entry var studioWindowActions: StudioWindowActions?
}

/// The Sessions list's Remove command, for the menu item that carries ⌘⌫.
@MainActor
struct StudioSessionRemovalCommand {
  let title: String
  let isEnabled: Bool
  let perform: @MainActor () -> Void
}

extension FocusedValues {
  /// Published by the Sessions list only while it has focus, so ⌘⌫ never reaches it from a text field.
  @Entry var studioSessionRemoval: StudioSessionRemovalCommand?
}
