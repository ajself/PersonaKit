import ContextCore
import SwiftUI

/// Reviews a removal plan: one row per item with its checkbox and reason, the cleanup choice, and whatever
/// blocks, stops, or qualifies the plan.
struct StudioRemovalSheetView: View {
  let state: WorkspaceRemovalSheetState
  let onToggleRow: (ReferenceNode) -> Void
  let onSetCleanup: (Bool) -> Void
  let onCancel: () -> Void
  let onApply: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 4) {
        Text(state.title)
          .font(.title2)
          .fontWeight(.semibold)

        Text("Checked items move to the Trash. You can undo from the Sessions panel.")
          .foregroundStyle(.secondary)
      }
      .padding()

      Divider()

      content
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

      Divider()

      footer
        .padding()
    }
    .frame(minWidth: 520, idealWidth: 580, minHeight: 380, idealHeight: 480)
    .interactiveDismissDisabled(state.isApplying)
  }

  @ViewBuilder
  private var content: some View {
    if state.plan == nil {
      VStack(alignment: .leading, spacing: 8) {
        if state.isLoading {
          ProgressView("Loading the library…")
            .controlSize(.small)
        }
        messages
      }
      .padding()
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(state.rows) { row in
              rowView(row)
            }
          }

          messages
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
      }
    }
  }

  private func rowView(_ row: WorkspaceRemovalRow) -> some View {
    Toggle(
      isOn: Binding(
        get: { row.isRemoved },
        set: { _ in onToggleRow(row.node) }
      )
    ) {
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title)
          .lineLimit(1)
          .truncationMode(.middle)

        Text(row.reasonText)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .toggleStyle(.checkbox)
    .disabled(row.isLocked || !state.canEdit)
    .accessibilityIdentifier("removal-row-\(row.node.type.rawValue)-\(row.node.id)")
  }

  @ViewBuilder
  private var messages: some View {
    let plan = state.plan
    let stops =
      (plan?.blockers.map(WorkspaceRemovalText.blocker) ?? [])
      + (plan?.hardStops.map(WorkspaceRemovalText.hardStop) ?? [])
      + (plan?.conflicts.map(WorkspaceRemovalText.conflict) ?? [])
      + (plan?.rejections.map(WorkspaceRemovalText.rejection) ?? [])
    let warnings = plan?.warnings.map(WorkspaceRemovalText.warning) ?? []

    if let errorMessage = state.errorMessage {
      messageLine(errorMessage, systemImage: "exclamationmark.octagon", tint: .red)
    }

    if let applyErrorMessage = state.applyErrorMessage {
      messageLine(applyErrorMessage, systemImage: "exclamationmark.octagon", tint: .red)
        .accessibilityIdentifier("removal-apply-error")
    }

    ForEach(Array(stops.enumerated()), id: \.offset) { _, text in
      messageLine(text, systemImage: "nosign", tint: .red)
    }

    ForEach(Array(warnings.enumerated()), id: \.offset) { _, text in
      messageLine(text, systemImage: "exclamationmark.triangle", tint: .orange)
    }
  }

  private func messageLine(_ text: String, systemImage: String, tint: Color) -> some View {
    Label {
      Text(text)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    } icon: {
      Image(systemName: systemImage)
        .foregroundStyle(tint)
    }
    .font(.callout)
  }

  private var footer: some View {
    HStack(spacing: 12) {
      Toggle(
        "Also remove what nothing else will use",
        isOn: Binding(
          get: { state.request.cleanup },
          set: { onSetCleanup($0) }
        )
      )
      .toggleStyle(.checkbox)
      .disabled(state.isApplying)

      Spacer()

      if state.isApplying || (state.plan != nil && state.fingerprint == nil && state.errorMessage == nil) {
        ProgressView()
          .controlSize(.small)
      }

      Button("Cancel", action: onCancel)
        .keyboardShortcut(.cancelAction)
        .disabled(state.isApplying)

      Button(state.applyTitle, role: .destructive, action: onApply)
        .keyboardShortcut(.defaultAction)
        .disabled(!state.canApply)
        .accessibilityIdentifier("removal-apply")
    }
  }
}

/// The Sessions panel's banner after a removal: what moved, and Undo until dismissed or replaced.
struct StudioRemovalUndoBannerView: View {
  let state: WorkspaceRemovalUndoState
  let onUndo: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: "trash")
        .foregroundStyle(.secondary)

      VStack(alignment: .leading, spacing: 2) {
        Text(state.message)
          .lineLimit(1)
          .truncationMode(.middle)

        if let errorMessage = state.errorMessage {
          Text(errorMessage)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      Spacer(minLength: 8)

      if state.isRestoring {
        ProgressView()
          .controlSize(.small)
      }

      Button("Undo", action: onUndo)
        .disabled(state.isRestoring)
        .accessibilityIdentifier("removal-undo")

      Button(action: onDismiss) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless)
      .disabled(state.isRestoring)
      .help("Dismiss")
      .accessibilityLabel("Dismiss")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary.opacity(0.2))
  }
}
