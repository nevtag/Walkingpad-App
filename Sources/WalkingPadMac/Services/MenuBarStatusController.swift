import AppKit
import Combine
import SwiftUI
import WalkingPadCore

enum MenuBarMetric: String, CaseIterable, Identifiable {
    case speed
    case distance
    case time
    case steps

    var id: Self { self }

    var title: String {
        switch self {
        case .speed: L10n.text("Tempo")
        case .distance: L10n.text("Distanz")
        case .time: L10n.text("Zeit")
        case .steps: L10n.text("Schritte")
        }
    }

    var symbol: String {
        switch self {
        case .speed: "speedometer"
        case .distance: "ruler"
        case .time: "timer"
        case .steps: "shoeprints.fill"
        }
    }

    var placeholder: String {
        switch self {
        case .speed: L10n.text("– km/h")
        case .distance: L10n.text("– km")
        case .time: "–:––"
        case .steps: L10n.text("– Schr.")
        }
    }
}

@MainActor
final class MenuBarStatusController: NSObject, ObservableObject {
    @Published private(set) var enabledMetrics: Set<MenuBarMetric>
    @Published private(set) var displayText: String
    @Published private(set) var showsControls: Bool

    var displaySummary: String {
        displayText.isEmpty ? L10n.text("Nur App-Symbol") : displayText
    }

    private enum PreferenceKey {
        static let metrics = "walkingPad.menuBarMetrics"
        static let legacyMetric = "walkingPad.menuBarMetric"
        static let showsControls = "walkingPad.menuBarControls"
    }

    private let preferences: UserDefaults
    private var statusItem: NSStatusItem?
    private var decreaseStatusItem: NSStatusItem?
    private var increaseStatusItem: NSStatusItem?
    private var startStopStatusItem: NSStatusItem?
    private var statusSubscriptions = Set<AnyCancellable>()
    private weak var observedBluetooth: WalkingPadBluetoothManager?
    private var openMainWindow: (() -> Void)?

    private var liveStatus: WalkingPadStatus? {
        guard let bluetooth = observedBluetooth, bluetooth.hasFreshStatus else { return nil }
        return bluetooth.status
    }

    /// At rest, +/- edits the next start, including when the pad reports Standby.
    private var targetForNextStart: Double? {
        guard let bluetooth = observedBluetooth, bluetooth.shouldOfferStart,
              bluetooth.preferredStartMode == .manual else { return nil }
        return bluetooth.manualTargetSpeed
    }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        if let savedMetrics = preferences.stringArray(forKey: PreferenceKey.metrics) {
            enabledMetrics = Set(savedMetrics.compactMap(MenuBarMetric.init(rawValue:)))
        } else if
            let legacyMetric = preferences.string(forKey: PreferenceKey.legacyMetric)
                .flatMap(MenuBarMetric.init(rawValue:))
        {
            enabledMetrics = [legacyMetric]
        } else {
            enabledMetrics = [.speed]
        }
        if preferences.object(forKey: PreferenceKey.showsControls) == nil {
            showsControls = true
        } else {
            showsControls = preferences.bool(forKey: PreferenceKey.showsControls)
        }
        displayText = ""
        super.init()
        updateDisplay()
    }

    func start(observing bluetooth: WalkingPadBluetoothManager) {
        if statusItem == nil {
            installStatusItems()
        }

        guard observedBluetooth !== bluetooth else {
            updateDisplay()
            updateControlItems()
            return
        }

        observedBluetooth = bluetooth
        statusSubscriptions.removeAll()
        let deviceState = Publishers.CombineLatest4(
            bluetooth.$status,
            bluetooth.$profile,
            bluetooth.$isReady,
            bluetooth.$modeUpdateState
        )
        let controlState = Publishers.CombineLatest4(
            bluetooth.$pendingSpeedTarget,
            bluetooth.$isStartPending,
            bluetooth.$isStopPending,
            bluetooth.$preferredStartMode
        )

        deviceState
            .combineLatest(controlState, bluetooth.$hasFreshStatus, bluetooth.$manualTargetSpeed)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateDisplay()
                self.updateControlItems()
            }
            .store(in: &statusSubscriptions)
    }

    func setWindowOpener(_ action: @escaping () -> Void) {
        openMainWindow = action
    }

    /// AppKit status items do not redraw automatically when a SwiftUI setting changes.
    func refreshLocalizedPresentation() {
        updateDisplay()
        updateControlItems()
    }

    func isEnabled(_ metric: MenuBarMetric) -> Bool {
        enabledMetrics.contains(metric)
    }

    func setEnabled(_ enabled: Bool, for metric: MenuBarMetric) {
        var updatedMetrics = enabledMetrics
        if enabled {
            updatedMetrics.insert(metric)
        } else {
            updatedMetrics.remove(metric)
        }
        guard updatedMetrics != enabledMetrics else { return }

        enabledMetrics = updatedMetrics
        preferences.set(
            MenuBarMetric.allCases
                .filter(updatedMetrics.contains)
                .map(\.rawValue),
            forKey: PreferenceKey.metrics
        )
        updateDisplay()
    }

    func setShowsControls(_ showsControls: Bool) {
        guard self.showsControls != showsControls else { return }
        self.showsControls = showsControls
        preferences.set(showsControls, forKey: PreferenceKey.showsControls)
        updateControlVisibility()
    }

    private func installStatusItems() {
        // Create in reverse visual order for the initial AppKit layout:
        // START/STOPP · Statusanzeige · − · +
        increaseStatusItem = makeControlStatusItem(
            symbol: "plus",
            action: #selector(increaseSpeed),
            autosaveName: "\(AppMetadata.bundleIdentifier).menu.v2.increase"
        )
        decreaseStatusItem = makeControlStatusItem(
            symbol: "minus",
            action: #selector(decreaseSpeed),
            autosaveName: "\(AppMetadata.bundleIdentifier).menu.v2.decrease"
        )

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        guard let button = item.button else { return }

        item.autosaveName = "\(AppMetadata.bundleIdentifier).menu.v2.status"
        button.target = self
        button.action = #selector(showMainWindow)
        button.sendAction(on: [.leftMouseUp])
        button.imagePosition = .imageLeading

        startStopStatusItem = makeControlStatusItem(
            symbol: "stop.circle.fill",
            action: #selector(stopWalkingPad),
            autosaveName: "\(AppMetadata.bundleIdentifier).menu.v2.stop"
        )
        // Act on the symbol that was pressed. An A2 update between mouse down
        // and mouse up must never turn a press on STOP into a START.
        startStopStatusItem?.button?.sendAction(on: [.leftMouseDown])

        updateDisplay()
        updateControlVisibility()
        updateControlItems()
    }

    private func makeControlStatusItem(
        symbol: String,
        action: Selector,
        autosaveName: String
    ) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = autosaveName
        if let button = item.button {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.target = self
            button.action = action
            button.sendAction(on: [.leftMouseUp])
        }
        return item
    }

    private func updateDisplay() {
        let activeMetrics = MenuBarMetric.allCases.filter(enabledMetrics.contains)
        displayText = activeMetrics
            .map { formattedValue($0, for: liveStatus) }
            .joined(separator: " · ")

        guard let button = statusItem?.button else { return }
        let symbol = activeMetrics.count == 1
            ? activeMetrics[0].symbol
            : "figure.walk"
        let image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: "WalkingPad"
        )
        image?.isTemplate = true
        button.image = image
        button.title = displayText
        button.toolTip = L10n.text("WalkingPad. Klicken, um die App zu öffnen.")
        let accessibilitySummary = activeMetrics.isEmpty
            ? L10n.text("keine Werte ausgewählt")
            : activeMetrics
                .map { "\($0.title) \(formattedValue($0, for: liveStatus))" }
                .joined(separator: ", ")
        button.setAccessibilityLabel(L10n.format("WalkingPad: %@", accessibilitySummary))
        button.setAccessibilityHelp(L10n.text("Öffnet das WalkingPad-Fenster"))
    }

    private func updateControlVisibility() {
        decreaseStatusItem?.isVisible = showsControls
        increaseStatusItem?.isVisible = showsControls
        startStopStatusItem?.isVisible = showsControls
    }

    private func updateControlItems() {
        let bluetooth = observedBluetooth
        let status = liveStatus
        let isReady = bluetooth?.isReady == true
        let modeUpdating = bluetooth?.modeUpdateState.isUpdating == true
        let speedControlAvailable = isReady
            && (targetForNextStart != nil || (status?.mode == .manual && status?.isRunning == true))
            && !modeUpdating
            && bluetooth?.isStartPending != true
            && bluetooth?.isStopPending != true
        let minimumTenths = WalkingPadSpeedControlState.minimumTenths
        let maximumTenths = bluetooth?.effectiveMaximumSpeedTenths ?? minimumTenths
        let effectiveSpeed = targetForNextStart ?? bluetooth?.pendingSpeedTarget ?? status?.speedKilometersPerHour
        let effectiveTenths = effectiveSpeed.map {
            min(maximumTenths, max(minimumTenths, Int(($0 * 10).rounded())))
        }

        configureSpeedButton(
            decreaseStatusItem?.button,
            isEnabled: speedControlAvailable
                && (effectiveTenths.map { $0 > minimumTenths } ?? false),
            label: L10n.text("WalkingPad: Tempo verringern"),
            actionDescription: L10n.text("Tempo um 0,1 km/h verringern")
        )
        configureSpeedButton(
            increaseStatusItem?.button,
            isEnabled: speedControlAvailable
                && (effectiveTenths.map { $0 < maximumTenths } ?? false),
            label: L10n.text("WalkingPad: Tempo erhöhen"),
            actionDescription: L10n.text("Tempo um 0,1 km/h erhöhen")
        )

        if let button = startStopStatusItem?.button {
            let shouldOfferStart = bluetooth?.shouldOfferStart ?? false
            let symbolName = shouldOfferStart ? "play.circle.fill" : "stop.circle.fill"
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            image?.isTemplate = true
            button.image = image
            button.action = shouldOfferStart ? #selector(startWalkingPad) : #selector(stopWalkingPad)

            if shouldOfferStart {
                button.isEnabled = isReady && !modeUpdating
                button.setAccessibilityLabel(L10n.text("WalkingPad starten"))

                if modeUpdating {
                    button.toolTip = L10n.text("Moduswechsel wird noch bestätigt")
                    button.setAccessibilityHelp(L10n.text("Das WalkingPad kann nach dem bestätigten Moduswechsel gestartet werden"))
                } else {
                    let mode = (bluetooth?.preferredStartMode ?? .manual).displayName
                    button.toolTip = L10n.format("WalkingPad in der Betriebsart %@ starten", mode)
                    button.setAccessibilityHelp(L10n.format("Startet das WalkingPad in der Betriebsart %@", mode))
                }
            } else {
                // STOPP remains repeatable until the pad itself reports that it
                // has stopped. A lost BLE write must not disable the primary
                // stop control.
                button.isEnabled = isReady
                button.setAccessibilityLabel(L10n.text("WalkingPad stoppen"))

                if !isReady {
                    button.toolTip = L10n.text("WalkingPad nicht verbunden")
                    button.setAccessibilityHelp(L10n.text("WalkingPad ist nicht verbunden"))
                } else if bluetooth?.isStopPending == true {
                    button.toolTip = L10n.text("WalkingPad wird gestoppt")
                    button.setAccessibilityHelp(L10n.text("Der STOPP-Befehl wurde bereits gesendet"))
                } else {
                    button.toolTip = L10n.text("WalkingPad stoppen")
                    button.setAccessibilityHelp(L10n.text("Sendet den STOPP-Befehl an das WalkingPad"))
                }
            }
        }
    }

    private func configureSpeedButton(
        _ button: NSStatusBarButton?,
        isEnabled: Bool,
        label: String,
        actionDescription: String
    ) {
        guard let button else { return }
        button.isEnabled = isEnabled

        let stateDescription: String
        let bluetooth = observedBluetooth
        if bluetooth?.isReady != true {
            stateDescription = L10n.text("WalkingPad nicht verbunden")
        } else if bluetooth?.isStartPending == true {
            stateDescription = L10n.text("WalkingPad wird gestartet")
        } else if bluetooth?.isStopPending == true {
            stateDescription = L10n.text("WalkingPad wird gestoppt")
        } else if bluetooth?.modeUpdateState.isUpdating == true {
            stateDescription = L10n.text("Moduswechsel wird noch bestätigt")
        } else if let target = targetForNextStart {
            stateDescription = L10n.format("Ziel %.1f km/h", target)
        } else if liveStatus == nil {
            stateDescription = L10n.text("Aktuelles Tempo noch nicht empfangen")
        } else if liveStatus?.mode != .manual {
            stateDescription = L10n.text("Tempo ist nur im manuellen Modus direkt regelbar")
        } else if let target = bluetooth?.pendingSpeedTarget {
            let actual = liveStatus?.speedKilometersPerHour
            stateDescription = actual.map {
                L10n.format("Ziel %.1f km/h · Ist %.1f km/h", target, $0)
            } ?? L10n.format("Ziel %.1f km/h", target)
        } else if let speed = liveStatus?.speedKilometersPerHour {
            stateDescription = L10n.format("Aktuell %.1f km/h", speed)
        } else {
            stateDescription = L10n.text("Aktuelles Tempo noch nicht empfangen")
        }

        button.toolTip = "\(actionDescription) · \(stateDescription)"
        button.setAccessibilityLabel(label)
        button.setAccessibilityHelp("\(actionDescription). \(stateDescription).")
    }

    private func formattedValue(
        _ metric: MenuBarMetric,
        for status: WalkingPadStatus?
    ) -> String {
        guard let status else { return metric.placeholder }

        switch metric {
        case .speed:
            return L10n.format("%.1f km/h", status.speedKilometersPerHour)
        case .distance:
            return L10n.format("%.2f km", status.distanceKilometers)
        case .time:
            return formatDuration(status.elapsedSeconds)
        case .steps:
            return L10n.format("%@ Schr.", status.steps.formatted())
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let remainder = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }

    @objc private func showMainWindow() {
        let application = NSApplication.shared
        if let window = mainWindow(in: application) {
            present(window)
        } else {
            openMainWindow?()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.mainWindow(in: application) else { return }
                self.present(window)
                application.activate()
            }
        }
        application.activate()
    }

    @objc private func decreaseSpeed() {
        adjustSpeed(by: -1)
    }

    @objc private func increaseSpeed() {
        adjustSpeed(by: 1)
    }

    private func adjustSpeed(by steps: Int) {
        guard let bluetooth = observedBluetooth else { return }
        if targetForNextStart != nil, !bluetooth.modeUpdateState.isUpdating {
            bluetooth.adjustManualTargetSpeed(by: steps)
        } else {
            bluetooth.adjustSpeed(by: steps)
        }
    }

    @objc private func startWalkingPad() {
        guard let bluetooth = observedBluetooth, bluetooth.shouldOfferStart,
              !bluetooth.modeUpdateState.isUpdating else { return }
        bluetooth.startBelt(in: bluetooth.preferredStartMode)
    }

    @objc private func stopWalkingPad() {
        observedBluetooth?.stopBelt()
    }

    private func mainWindow(in application: NSApplication) -> NSWindow? {
        application.windows.first {
            $0.identifier == WalkingPadWindow.mainIdentifier
        } ?? application.windows.first {
            $0.title == "WalkingPad SF-2310" && $0.canBecomeKey
        }
    }

    private func present(_ window: NSWindow) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }
}

enum WalkingPadWindow {
    static let sceneID = "main"
    static let mainIdentifier = NSUserInterfaceItemIdentifier(
        "\(AppMetadata.bundleIdentifier).main-window"
    )
}

struct MainWindowMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        MainWindowMarkerView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class MainWindowMarkerView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.identifier = WalkingPadWindow.mainIdentifier
        window?.isReleasedWhenClosed = false
    }
}
