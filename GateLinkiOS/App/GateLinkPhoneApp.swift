import SwiftUI

@main
struct GateLinkPhoneApp: App {
    @State private var model = PhoneModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
