import SwiftUI
import VisionKit

/// Live camera view that reports scanned QR payloads once.
struct QRScannerView: UIViewControllerRepresentable {
    let found: ([String]) -> Void

    static var isSupported: Bool { DataScannerViewController.isSupported }
    static var isAvailable: Bool { DataScannerViewController.isAvailable }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(found: found)
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: ([String]) -> Void
        private var reported = false

        init(found: @escaping ([String]) -> Void) {
            self.found = found
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            let payloads = allItems.compactMap { item -> String? in
                guard case .barcode(let code) = item else { return nil }
                return code.payloadStringValue
            }
            guard !reported, !payloads.isEmpty else { return }
            reported = true
            found(payloads)
        }
    }
}
