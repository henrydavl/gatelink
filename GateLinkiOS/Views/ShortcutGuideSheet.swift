import SwiftUI
import UIKit

/// Explains how to set up a 1-tap Shortcut that unlocks GateLink, copies
/// `<password><6-digit code>`, and immediately opens GlobalProtect.
struct ShortcutGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private let shortcutsURL = URL(string: "shortcuts://")!

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Chain GateLink with Apple's Shortcuts app so one tap verifies Face ID, copies a fresh password + 6-digit code, and opens GlobalProtect right to its Sign in screen.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Section("Create the Shortcut (once)") {
                    stepRow(
                        number: "1",
                        title: "Open Shortcuts and tap +",
                        detail: "Create a new shortcut named Connect VPN."
                    )
                    stepRow(
                        number: "2",
                        title: "Add GateLink: Copy VPN Login",
                        detail: "Search for GateLink and select Copy VPN Login. GateLink waits for the next code automatically if fewer than 8 seconds remain."
                    )
                    stepRow(
                        number: "3",
                        title: "Add Scripting: Open App",
                        detail: "Search for Open App, tap App, and choose GlobalProtect."
                    )
                    stepRow(
                        number: "4",
                        title: "Pin it anywhere",
                        detail: "Add that Shortcut to Control Center, your Home Screen, Lock Screen, Action Button, or Back Tap."
                    )
                }

                if UIApplication.shared.canOpenURL(shortcutsURL) {
                    Section {
                        Button("Open Shortcuts App", systemImage: "arrow.up.forward.app") {
                            openURL(shortcutsURL)
                        }
                    }
                }

                Section("Privacy & Clipboard") {
                    Label("The copied password + code is marked local-only (never sent via Universal Clipboard) and expires automatically after 30 seconds.", systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("1-Tap Shortcut Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func stepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.accentColor, in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
