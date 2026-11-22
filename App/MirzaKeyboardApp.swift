import SwiftUI

@main
struct MirzaKeyboardApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView(model: model, session: model.session)
                // Persian, right to left, whatever the phone's language is.
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "fa_IR"))
                .onOpenURL { model.open($0) }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { model.refreshAccount() }
                    if phase == .background { model.showReturnHint = false }
                }
        }
    }
}
