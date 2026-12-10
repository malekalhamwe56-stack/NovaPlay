import SwiftUI

struct RootView: View {
    @ObservedObject private var actions = AppActions.shared
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            Tab("الرئيسية", systemImage: "house.fill", value: 0) {
                NavigationStack { HomeView() }
            }
            Tab("الأجهزة", systemImage: "gamecontroller.fill", value: 1) {
                NavigationStack { DevicesView() }
            }
            Tab("اللقطات", systemImage: "record.circle.fill", value: 2) {
                NavigationStack { ClipsView() }
            }
            Tab("الإعدادات", systemImage: "gearshape.fill", value: 3) {
                NavigationStack { SettingsView() }
            }
        }
        .onOpenURL { actions.handle($0) }
        .onChange(of: actions.pendingPlay != nil) { if actions.pendingPlay != nil { tab = 0 } }
    }
}
