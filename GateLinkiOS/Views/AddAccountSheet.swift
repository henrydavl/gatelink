import AVFoundation
import GateLinkKit
import PhotosUI
import SwiftUI
import UIKit

/// Adds a 2FA account from a QR code (camera, Photos, or clipboard) or from
/// a pasted `otpauth://` URI or Base32 secret key.
struct AddAccountSheet: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss

    @State private var scanned: AccountDraft?
    @State private var photo: PhotosPickerItem?
    @State private var scanning = false
    @State private var manualInput = ""
    @State private var name = ""
    @State private var username = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("From a QR code") {
                    if let scanned {
                        Label(
                            "Found \(scanned.account.issuer)\(scanned.account.label.isEmpty ? "" : " (\(scanned.account.label))")",
                            systemImage: "checkmark.circle.fill"
                        )
                        .foregroundStyle(.green)
                    }
                    if QRScannerView.isSupported {
                        Button("Scan with Camera", systemImage: "camera") {
                            Task { await openCamera() }
                        }
                    }
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("Choose QR Image…", systemImage: "photo")
                    }
                    Button("Paste QR Image", systemImage: "doc.on.clipboard") {
                        scanPasteboard()
                    }
                }

                Section("Or enter it manually") {
                    TextField("otpauth://totp/… or JBSWY3DP…", text: $manualInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Name (optional), e.g. Company VPN", text: $name)
                }

                Section {
                    TextField("VPN username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("The login name for GlobalProtect. Defaults to the account label in the QR code.")
                }

                if let error {
                    Section {
                        ErrorCallout(message: error)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .navigationTitle("Add 2FA Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await save() } }
                        .disabled(saving || (scanned == nil && manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let image = UIImage(data: data)?.cgImage
                    else {
                        error = "Could not open that image."
                        return
                    }
                    scan { try QRCodeReader.otpAuthURI(in: image) }
                }
            }
            .fullScreenCover(isPresented: $scanning) {
                NavigationStack {
                    QRScannerView { payloads in
                        scanning = false
                        scan { try QRCodeReader.otpAuthURI(inPayloads: payloads) }
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan 2FA QR Code")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { scanning = false }
                        }
                    }
                }
            }
        }
    }

    private func openCamera() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            error = "GateLink cannot use the camera. Allow camera access in Settings > Privacy & Security > Camera."
            return
        }
        guard QRScannerView.isAvailable else {
            error = "Camera scanning is unavailable right now. Choose a QR image from Photos instead."
            return
        }
        scanning = true
    }

    private func scanPasteboard() {
        guard let image = UIPasteboard.general.image?.cgImage else {
            error = "The clipboard does not contain an image."
            return
        }
        scan { try QRCodeReader.otpAuthURI(in: image) }
    }

    private func scan(_ read: () throws -> OTPAuthURI) {
        do {
            let draft = AccountDraft(uri: try read())
            scanned = draft
            manualInput = ""
            if username.isEmpty {
                username = draft.account.username
            }
            error = nil
        } catch {
            scanned = nil
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            var draft: AccountDraft
            if !manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft = try AccountDraft.fromManualInput(manualInput, issuer: name, username: username)
            } else if let scanned {
                draft = scanned
                let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedUser.isEmpty { draft.account.username = trimmedUser }
                let trimmedIssuer = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedIssuer.isEmpty { draft.account.issuer = trimmedIssuer }
            } else {
                return
            }
            guard try await model.add(draft) else {
                error = "Unlock cancelled. The account was not saved."
                return
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
