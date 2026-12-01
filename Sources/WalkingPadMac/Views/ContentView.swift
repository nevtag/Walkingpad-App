import AppKit
import Charts
import SwiftUI
import WalkingPadCore

private enum SidebarDestination: CaseIterable, Identifiable {
    case dashboard
    case options

    var id: Self { self }

    var title: String {
        switch self {
        case .dashboard: "WalkingPad"
        case .options: L10n.text("Optionen", table: "UI")
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "figure.walk"
        case .options: "gearshape"
        }
    }
}

struct ContentView: View {
    // L10n resolves strings on demand. Passing the preference as a view input
    // invalidates localized bodies without resetting their navigation or drafts.
    let languagePreference: String
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var bluetooth: WalkingPadBluetoothManager
    @EnvironmentObject private var menuBarStatus: MenuBarStatusController
    @State private var destination = SidebarDestination.dashboard
    @State private var speedControl = WalkingPadSpeedControlState()
    @State private var selectedMode = WalkingPadMode.manual
    @State private var preservesExplicitStandbySelection = false

    var body: some View {
        NavigationSplitView {
            DeviceSidebar(languagePreference: languagePreference, destination: $destination)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 360)
        } detail: {
            switch destination {
            case .dashboard:
                DashboardView(
                    languagePreference: languagePreference,
                    speedControl: $speedControl,
                    selectedMode: $selectedMode,
                    preservesExplicitStandbySelection: $preservesExplicitStandbySelection
                )
            case .options:
                OptionsView()
            }
        }
        .onChange(of: bluetooth.status?.mode) { _, mode in
            guard let mode else { return }
            if mode == .standby {
                // A stopped SF-2310 normally reports Standby. Keep the last
                // usable start mode unless Standby was deliberately selected.
                return
            }
            if preservesExplicitStandbySelection {
                // A deliberate Standby selection remains visible while the
                // band is stopped. A real (possibly menu-bar initiated) start
                // releases it again.
                guard bluetooth.isStartPending || bluetooth.status?.isRunning == true else { return }
                preservesExplicitStandbySelection = false
            }
            selectedMode = mode
        }
        .onChange(of: bluetooth.preferredStartMode) { _, mode in
            guard mode != .standby, !preservesExplicitStandbySelection else { return }
            selectedMode = mode
        }
        .onChange(of: bluetooth.status?.isRunning) { _, isRunning in
            guard isRunning == true, preservesExplicitStandbySelection else { return }
            preservesExplicitStandbySelection = false
            if let mode = bluetooth.status?.mode, mode != .standby {
                selectedMode = mode
            } else {
                selectedMode = bluetooth.preferredStartMode
            }
        }
        .onAppear {
            if !preservesExplicitStandbySelection {
                selectedMode = bluetooth.preferredStartMode
            }
            menuBarStatus.setWindowOpener {
                openWindow(id: WalkingPadWindow.sceneID)
            }
        }
        .background(MainWindowMarker().frame(width: 0, height: 0))
    }
}

private struct DeviceSidebar: View {
    let languagePreference: String
    @EnvironmentObject private var bluetooth: WalkingPadBluetoothManager
    @Binding var destination: SidebarDestination

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(nsImage: AppIconProvider.image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 38, height: 38)
                        .accessibilityHidden(true)

                    Text("WalkingPad SF-2310")
                        .font(.headline)
                }
                .padding(.bottom, 4)

                ForEach(SidebarDestination.allCases) { item in
                    Button {
                        destination = item
                    } label: {
                        HStack(spacing: 8) {
                            Label(item.title, systemImage: item.symbol)
                            Spacer(minLength: 8)
                            if item == .dashboard, let connection = compactConnectionState {
                                SidebarConnectionIndicator(connection: connection)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            destination == item ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(destination == item ? .isSelected : [])
                }
            }
            .padding()

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Label(L10n.text("Gefundene WalkingPads", table: "UI"), systemImage: "antenna.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))

                HStack {
                    Button {
                        bluetooth.startScanning()
                    } label: {
                        Label(L10n.text("Suchen", table: "UI"), systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!bluetooth.canStartScanning || bluetooth.connectionState == .scanning)

                    Button(L10n.text("Stoppen", table: "UI")) {
                        bluetooth.stopScanning()
                    }
                    .buttonStyle(.bordered)
                    .disabled(bluetooth.connectionState != .scanning)
                }

                if bluetooth.canReconnectRememberedDevice {
                    Button {
                        bluetooth.reconnectRememberedDevice()
                    } label: {
                        Label(L10n.text("Erneut verbinden", table: "UI"), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding()

            Divider()

            if bluetooth.devices.isEmpty {
                Spacer(minLength: 0)
            } else {
                List(bluetooth.devices) { device in
                    Button {
                        destination = .dashboard
                        bluetooth.connect(to: device)
                    } label: {
                        DeviceRow(device: device, matchDescription: L10n.text("Passendes Gerät", table: "UI"))
                    }
                    .buttonStyle(.plain)
                    .disabled(!bluetooth.canStartScanning)
                }
                .listStyle(.sidebar)
            }
        }
        .navigationTitle("WalkingPad")
    }

    private var compactConnectionState: SidebarConnectionInfo? {
        switch bluetooth.connectionState {
        case .ready:
            SidebarConnectionInfo(title: L10n.text("Verbunden", table: "UI"), color: .green)
        case .scanning:
            SidebarConnectionInfo(title: L10n.text("Suche …", table: "UI"), color: .blue)
        case .connecting, .discovering:
            SidebarConnectionInfo(title: L10n.text("Verbinden …", table: "UI"), color: .orange)
        case .failed:
            SidebarConnectionInfo(title: L10n.text("Fehler", table: "UI"), color: .red)
        case .bluetoothUnavailable:
            SidebarConnectionInfo(title: L10n.text("Bluetooth aus", table: "UI"), color: .red)
        case .idle, .disconnected:
            nil
        }
    }
}

private struct SidebarConnectionInfo {
    let title: String
    let color: Color
}

private struct SidebarConnectionIndicator: View {
    let connection: SidebarConnectionInfo

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(connection.color)
                .frame(width: 7, height: 7)
            Text(connection.title)
                .lineLimit(1)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.secondary)
    }
}

private struct DeviceRow: View {
    let device: DiscoveredDevice
    let matchDescription: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "figure.walk.circle.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(device.name)
                    .lineLimit(1)
                Text(matchDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
            Text("\(device.rssi) dBm")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

private struct DashboardView: View {
    let languagePreference: String
    @EnvironmentObject private var bluetooth: WalkingPadBluetoothManager
    @EnvironmentObject private var dailyDistance: DailyDistanceStore
    @Binding var speedControl: WalkingPadSpeedControlState
    @Binding var selectedMode: WalkingPadMode
    @Binding var preservesExplicitStandbySelection: Bool

    private let columns = [
        GridItem(.adaptive(minimum: 150), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                dailyDistanceChart
                metrics
                controls
            }
            .padding(28)
            .frame(maxWidth: 920, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            speedControl.setMaximumTenths(bluetooth.effectiveMaximumSpeedTenths)
            updateSpeedControl()
        }
        .onChange(of: bluetooth.effectiveMaximumSpeedTenths) { _, maximum in
            speedControl.setMaximumTenths(maximum)
        }
        .onChange(of: bluetooth.hasFreshStatus) { _, _ in
            speedControl.reset(actualSpeed: liveStatus?.speedKilometersPerHour)
            updateSpeedControl()
        }
        .onChange(of: bluetooth.status?.speedKilometersPerHour) { _, _ in
            updateSpeedControl()
        }
        .onChange(of: bluetooth.manualTargetSpeed) { _, _ in
            if isSafelyStopped || bluetooth.status == nil {
                updateSpeedControl()
            }
        }
        .onChange(of: bluetooth.status?.mode) { _, mode in
            if mode != .manual, !isSafelyStopped {
                speedControl.reset(actualSpeed: bluetooth.status?.speedKilometersPerHour)
            }
        }
    }

    private var dailyDistanceChart: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("Heute", table: "UI"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(L10n.format("%.2f km", dailyDistance.todayDistanceKilometers, table: "UI"))
                            .font(.title2.monospacedDigit().weight(.semibold))
                    }

                    Spacer()

                    Text(L10n.text("Letzte 7 Tage", table: "UI"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Chart(dailyDistance.lastSevenDays) { point in
                    LineMark(
                        x: .value(L10n.text("Zeit", table: "UI"), point.date),
                        y: .value(L10n.text("Strecke", table: "UI"), point.distanceKilometers)
                    )
                    .interpolationMethod(.linear)
                    .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(Color.accentColor)

                    PointMark(
                        x: .value(L10n.text("Zeit", table: "UI"), point.date),
                        y: .value(L10n.text("Strecke", table: "UI"), point.distanceKilometers)
                    )
                    .symbolSize(38)
                    .foregroundStyle(Color.accentColor)
                }
                .chartXScale(domain: chartDateDomain)
                .chartYScale(domain: 0...chartMaximumDistance)
                .chartXAxis {
                    AxisMarks(values: dailyDistance.lastSevenDays.map(\.date)) {
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel()
                    }
                }
                .chartXAxisLabel(L10n.text("Zeit", table: "UI"))
                .chartYAxisLabel(L10n.text("Strecke (km)", table: "UI"))
                .frame(height: 190)
                .accessibilityLabel(L10n.text("Tagesstrecke der letzten sieben Tage", table: "UI"))
                .accessibilityValue(
                    L10n.format(
                        "Heute %.2f Kilometer, in sieben Tagen %.2f Kilometer",
                        dailyDistance.todayDistanceKilometers,
                        weeklyDistance,
                        table: "UI"
                    )
                )
            }
            .padding(8)
        } label: {
            Label(L10n.text("Tagesstrecke", table: "UI"), systemImage: "chart.xyaxis.line")
        }
    }

    private var chartDateDomain: ClosedRange<Date> {
        let dates = dailyDistance.lastSevenDays.map(\.date)
        let start = dates.first ?? Date()
        let end = dates.last ?? start
        let edgePadding: TimeInterval = 6 * 60 * 60
        return start.addingTimeInterval(-edgePadding)...end.addingTimeInterval(edgePadding)
    }

    private var chartMaximumDistance: Double {
        max(0.5, (dailyDistance.lastSevenDays.map(\.distanceKilometers).max() ?? 0) * 1.15)
    }

    private var weeklyDistance: Double {
        dailyDistance.lastSevenDays.reduce(0) { $0 + $1.distanceKilometers }
    }

    private var liveStatus: WalkingPadStatus? {
        bluetooth.hasFreshStatus ? bluetooth.status : nil
    }

    private var metrics: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            MetricCard(
                title: L10n.text("Tempo", table: "UI"),
                value: liveStatus.map { L10n.number($0.speedKilometersPerHour, fractionDigits: 1) } ?? "–",
                unit: L10n.text("km/h", table: "UI"),
                symbol: "speedometer"
            )
            MetricCard(
                title: L10n.text("Zeit", table: "UI"),
                value: formatDuration(liveStatus?.elapsedSeconds),
                unit: "h:mm:ss",
                symbol: "timer"
            )
            MetricCard(
                title: L10n.text("Distanz", table: "UI"),
                value: liveStatus.map { L10n.number($0.distanceKilometers, fractionDigits: 2) } ?? "–",
                unit: L10n.text("km", table: "UI"),
                symbol: "point.topleft.down.to.point.bottomright.curvepath"
            )
            MetricCard(
                title: L10n.text("Schritte", table: "UI"),
                value: liveStatus.map { $0.steps.formatted() } ?? "–",
                unit: L10n.text("gesamt", table: "UI"),
                symbol: "shoeprints.fill"
            )
        }
    }

    private var controls: some View {
        GroupBox(L10n.text("Steuerung", table: "UI")) {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Picker(L10n.text("Betriebsart", table: "UI"), selection: modeSelection) {
                        ForEach(WalkingPadMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .tint(isSelectedModeConfirmed ? Color.green : Color.accentColor)

                    Button(L10n.text("Setzen", table: "UI")) {
                        bluetooth.setMode(selectedMode)
                    }
                    .disabled(
                        bluetooth.modeUpdateState.isUpdating
                            || bluetooth.isStartPending
                            || bluetooth.isStopPending
                    )
                }

                modeUpdateFeedback

                Divider()

                HStack(spacing: 12) {
                    Button {
                        // Slider release and +/- have already committed the
                        // next-start target. An unsent draft is not a command.
                        bluetooth.startBelt(in: selectedMode)
                    } label: {
                        Label(L10n.text("Start", table: "UI"), systemImage: "play.fill")
                            .frame(minWidth: 110)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(
                        selectedMode == .standby
                            || bluetooth.modeUpdateState.isUpdating
                            || bluetooth.isStartPending
                            || bluetooth.isStopPending
                            || !bluetooth.shouldOfferStart
                    )

                    Button(role: .destructive) {
                        bluetooth.stopBelt()
                    } label: {
                        Label(L10n.text("STOPP", table: "UI"), systemImage: "stop.fill")
                            .frame(minWidth: 110)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.text("Zieltempo", table: "UI"))
                            .font(.headline)
                        Spacer()
                        Text(L10n.format("%.1f km/h", speedControl.value, table: "UI"))
                            .font(.title3.monospacedDigit().weight(.semibold))
                    }

                    HStack(spacing: 12) {
                        Button {
                            stepOrConfigureSpeed(by: -1)
                        } label: {
                            Image(systemName: "minus")
                        }
                        .accessibilityLabel(L10n.text("Zieltempo verringern", table: "UI"))

                        if bluetooth.effectiveMaximumSpeedTenths > WalkingPadSpeedControlState.minimumTenths {
                            let maximumSpeed = Double(bluetooth.effectiveMaximumSpeedTenths) / 10
                            Slider(
                                value: Binding(
                                    get: { min(speedControl.value, maximumSpeed) },
                                    set: { speedControl.setDraft($0) }
                                ),
                                in: WalkingPadSpeedControlState.minimumSpeed...maximumSpeed,
                                step: WalkingPadSpeedControlState.speedStep
                            ) { editing in
                                if editing {
                                    speedControl.beginEditing()
                                } else {
                                    speedControl.finishEditing()
                                    submitSliderSpeed()
                                }
                            }
                        } else {
                            // A profile fixed at 0.5 km/h has no adjustable interval.
                            Divider().frame(maxWidth: .infinity)
                        }

                        Button {
                            stepOrConfigureSpeed(by: 1)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel(L10n.text("Zieltempo erhöhen", table: "UI"))
                    }
                    .disabled(!isManualSpeedControlAvailable || bluetooth.effectiveMaximumSpeedTenths == WalkingPadSpeedControlState.minimumTenths)

                    if selectedMode == .manual {
                        manualRampControl
                    }

                    if bluetooth.status?.mode == .automatic {
                        Label(
                            L10n.text("Im Automatikmodus steuern die Fußsensoren das Tempo: vorne schneller, mittig halten, hinten langsamer.", table: "UI"),
                            systemImage: "figure.walk.motion"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                }
            }
            .padding(8)
        }
        .disabled(!bluetooth.isReady)
    }

    private var isManualSpeedControlAvailable: Bool {
        guard bluetooth.isReady, let status = liveStatus,
              !bluetooth.modeUpdateState.isUpdating,
              !bluetooth.isStartPending,
              !bluetooth.isStopPending
        else { return false }

        return isSafelyStopped ? selectedMode == .manual : status.mode == .manual && status.isRunning
    }

    private var isSelectedModeConfirmed: Bool {
        bluetooth.isReady
            && liveStatus?.mode == selectedMode
            && !bluetooth.modeUpdateState.isUpdating
    }

    private var isSafelyStopped: Bool {
        bluetooth.shouldOfferStart
    }

    private var modeSelection: Binding<WalkingPadMode> {
        Binding(
            get: { selectedMode },
            set: { mode in
                selectedMode = mode
                preservesExplicitStandbySelection = mode == .standby
            }
        )
    }

    @ViewBuilder
    private var manualRampControl: some View {
        HStack(spacing: 10) {
            Text(L10n.text("Hochlaufzeit", table: "UI"))
                .font(.subheadline.weight(.medium))

            Spacer()

            Button {
                bluetooth.adjustManualRampMinutes(by: -1)
            } label: {
                Image(systemName: "minus")
            }
            .accessibilityLabel(L10n.text("Hochlaufzeit verkürzen", table: "UI"))
            .disabled(
                bluetooth.manualRampMinutes
                    <= WalkingPadBluetoothManager.minimumManualRampMinutes
            )

            Text(L10n.format("%d min", bluetooth.manualRampMinutes, table: "UI"))
                .font(.body.monospacedDigit().weight(.semibold))
                .frame(minWidth: 58)
                .accessibilityLabel(L10n.format("Hochlaufzeit: %d min", bluetooth.manualRampMinutes, table: "UI"))

            Button {
                bluetooth.adjustManualRampMinutes(by: 1)
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(L10n.text("Hochlaufzeit verlängern", table: "UI"))
            .disabled(
                bluetooth.manualRampMinutes
                    >= WalkingPadBluetoothManager.maximumManualRampMinutes
            )
        }
        .padding(.top, 4)
    }

    private func stepOrConfigureSpeed(by steps: Int) {
        guard isManualSpeedControlAvailable else { return }
        let target = isSafelyStopped
            ? bluetooth.adjustManualTargetSpeed(by: steps)
            : bluetooth.adjustSpeed(by: steps)
        if let target { speedControl.reset(actualSpeed: target) }
    }

    private func submitSliderSpeed() {
        guard speedControl.hasDraft else { return }
        let requestedSpeed = speedControl.submit()

        guard isManualSpeedControlAvailable else {
            updateSpeedControl()
            return
        }
        if isSafelyStopped {
            speedControl.reset(actualSpeed: bluetooth.setManualTargetSpeed(requestedSpeed))
        } else if bluetooth.setSpeed(requestedSpeed) {
            speedControl.reset(actualSpeed: bluetooth.manualTargetSpeed)
        } else {
            updateSpeedControl()
        }
    }

    private func updateSpeedControl() {
        let actualSpeed = liveStatus?.speedKilometersPerHour
        if actualSpeed == 0 || actualSpeed == nil {
            speedControl.reset(actualSpeed: bluetooth.manualTargetSpeed)
        } else {
            speedControl.synchronize(actualSpeed: actualSpeed)
        }
    }

    @ViewBuilder
    private var modeUpdateFeedback: some View {
        switch bluetooth.modeUpdateState {
        case .idle:
            EmptyView()
        case .updating(let mode):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.format("%@ wird gesetzt und vom WalkingPad zurückgelesen …", mode.displayName, table: "UI"))
            }
            .font(.caption)
        case .succeeded:
            EmptyView()
        case .failed(_, let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private func formatDuration(_ seconds: Int?) -> String {
        guard let seconds else { return "–" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        return String(format: "%d:%02d:%02d", hours, minutes, remainder)
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let unit: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(unit)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(.separator.opacity(0.5), lineWidth: 1)
        }
    }
}
