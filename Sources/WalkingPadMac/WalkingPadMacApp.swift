import AppKit
import SwiftUI
import WalkingPadCore

@main
struct WalkingPadMacApp: App {
    @NSApplicationDelegateAdaptor(WalkingPadApplicationDelegate.self)
    private var applicationDelegate
    @StateObject private var bluetoothManager = WalkingPadBluetoothManager()
    @StateObject private var menuBarStatusController = MenuBarStatusController()
    @AppStorage(L10n.languagePreferenceKey) private var languagePreference = L10n.systemLanguagePreference

    var body: some Scene {
        WindowGroup("WalkingPad SF-2310", id: WalkingPadWindow.sceneID) {
            ContentView(languagePreference: languagePreference)
                .environmentObject(bluetoothManager)
                .environmentObject(bluetoothManager.dailyDistanceStore)
                .environmentObject(menuBarStatusController)
                .frame(minWidth: 900, minHeight: 620)
                .onAppear {
                    AppIconProvider.installAsApplicationIcon()
                    menuBarStatusController.start(observing: bluetoothManager)
                }
        }
        .defaultSize(width: 1040, height: 720)
        .onChange(of: languagePreference) { _, _ in
            menuBarStatusController.refreshLocalizedPresentation()
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
