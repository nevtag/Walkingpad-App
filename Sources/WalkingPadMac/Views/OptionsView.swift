import AppKit
import SwiftUI
import WalkingPadCore

struct OptionsView: View {
    @EnvironmentObject private var bluetooth: WalkingPadBluetoothManager
    @EnvironmentObject private var menuBarStatus: MenuBarStatusController
    @AppStorage(L10n.languagePreferenceKey) private var languagePreference = L10n.systemLanguagePreference
    @State private var showsDiagnostics = false
    @State private var maximumSpeedTenths: Int?
    @State private var maximumSpeedDraftIsDirty = false
    @State private var showMaximumSpeedConfirmation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                languagePicker
                rememberedConnection
                menuBarDisplay
                deviceProfile
                Button {
                    showsDiagnostics.toggle()
                } label: {
                    Label(
                        showsDiagnostics ? L10n.text("BLE-Diagnose ausblenden", table: "UI") : L10n.text("BLE-Diagnose anzeigen", table: "UI"),
                        systemImage: showsDiagnostics ? "chevron.up" : "chevron.down"
                    )
                }
                if showsDiagnostics {
                    diagnostics
                }
            }
            .padding(28)
            .frame(maxWidth: 920, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            seedMaximumSpeedIfNeeded()
        }
        .onChange(of: bluetooth.profile?.maximumSpeedTenths) { _, value in
            guard let value else {
                maximumSpeedTenths = nil
                maximumSpeedDraftIsDirty = false
                return
            }
            if !maximumSpeedDraftIsDirty || bluetooth.maximumSpeedUpdateState.isUpdating {
                maximumSpeedTenths = value
                maximumSpeedDraftIsDirty = false
            }
        }
        .onChange(of: bluetooth.maximumSpeedUpdateState) { _, state in
            if case .succeeded(let valueTenths) = state {
                maximumSpeedTenths = valueTenths
                maximumSpeedDraftIsDirty = false
            }
        }
        .alert(maximumSpeedConfirmationTitle, isPresented: $showMaximumSpeedConfirmation) {
            Button(L10n.text("Abbrechen", table: "UI"), role: .cancel) {}
            Button(L10n.text("Dauerhaft speichern", table: "UI")) {
                guard let maximumSpeedTenths else { return }
                bluetooth.setMaximumSpeed(Double(maximumSpeedTenths) / 10)
            }
        } message: {
            Text(L10n.text("Die Einstellung wird dauerhaft im WalkingPad gespeichert. Das Band startet dabei nicht und muss vollständig stillstehen.", table: "UI"))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Optionen", table: "UI"))
                .font(.largeTitle.bold())
            Text(L10n.text("Menüleiste, Geräteprofil und Verbindung", table: "UI"))
                .foregroundStyle(.secondary)
        }
    }

    private var languagePicker: some View {
        GroupBox {
            Picker(L10n.text("Sprache", table: "UI"), selection: Binding(
                get: { L10n.supportedLanguages.contains(languagePreference) ? languagePreference : L10n.systemLanguagePreference },
                set: { languagePreference = $0 }
            )) {
                Text(L10n.text("Systemsprache", table: "UI")).tag(L10n.systemLanguagePreference)
                ForEach(L10n.supportedLanguages, id: \.self) { code in
                    Text(verbatim: L10n.nativeLanguageName(code)).tag(code)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var rememberedConnection: some View {
        GroupBox(L10n.text("Verbindung", table: "UI")) {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent(L10n.text("Aktueller Status", table: "UI")) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(connectionStatusColor)
                            .frame(width: 8, height: 8)
                        Text(bluetooth.connectionState.title)
                    }
                }

                if let detail = bluetooth.connectionState.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                if bluetooth.connectionState.canDisconnect {
                    Button(
                        bluetooth.isReady ? L10n.text("Verbindung trennen", table: "UI") : L10n.text("Verbindungsversuch abbrechen", table: "UI"),
                        role: .destructive
                    ) {
                        bluetooth.disconnect()
                    }
                }

                if bluetooth.canReconnectRememberedDevice {
                    Button {
                        bluetooth.reconnectRememberedDevice()
                    } label: {
                        Label(L10n.text("Erneut verbinden", table: "UI"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                }

                LabeledContent(L10n.text("App-Version", table: "UI")) {
                    Text(AppMetadata.version)
                        .monospacedDigit()
                }

                Divider()

                Toggle(
                    L10n.text("Letztes WalkingPad merken und beim App-Start verbinden", table: "UI"),
                    isOn: Binding(
                        get: { bluetooth.remembersLastDevice },
                        set: { bluetooth.setRemembersLastDevice($0) }
                    )
                )

                Text(L10n.text("Beim Wiederverbinden werden nur Status und Profil gelesen. Das Band startet nicht automatisch.", table: "UI"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if bluetooth.rememberedDeviceIdentifier != nil {
                    Divider()

                    LabeledContent(L10n.text("Gemerktes Gerät", table: "UI")) {
                        Text(bluetooth.rememberedDeviceName ?? "WalkingPad")
                    }

                    Button(L10n.text("Gespeichertes Gerät vergessen", table: "UI"), role: .destructive) {
                        bluetooth.forgetRememberedDevice()
                    }
                } else if bluetooth.remembersLastDevice {
                    Text(L10n.text("Das nächste erfolgreich verbundene WalkingPad wird hier gespeichert.", table: "UI"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
    }

    private var connectionStatusColor: Color {
        switch bluetooth.connectionState {
        case .ready:
            .green
        case .scanning:
            .blue
        case .connecting, .discovering:
            .orange
        case .failed, .bluetoothUnavailable:
            .red
        case .idle, .disconnected:
            .secondary
        }
    }

    private var menuBarDisplay: some View {
        GroupBox(L10n.text("Menüleiste", table: "UI")) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("Angezeigte Werte", table: "UI"))
                    .font(.headline)

                HStack(spacing: 8) {
                    ForEach(MenuBarMetric.allCases) { metric in
                        Toggle(
                            isOn: Binding(
                                get: { menuBarStatus.isEnabled(metric) },
                                set: { menuBarStatus.setEnabled($0, for: metric) }
                            )
                        ) {
                            Label(metric.title, systemImage: metric.symbol)
                        }
                        .toggleStyle(.button)
                    }
                }

                Toggle(
                    L10n.text("Steuertasten START/STOPP und − / + anzeigen", table: "UI"),
                    isOn: Binding(
                        get: { menuBarStatus.showsControls },
                        set: { menuBarStatus.setShowsControls($0) }
                    )
                )

                LabeledContent(L10n.text("Aktuelle Anzeige", table: "UI")) {
                    Label(menuBarStatus.displaySummary, systemImage: "figure.walk")
                        .monospacedDigit()
                }

                Text(L10n.text("Jeder Werte-Button schaltet seine Anzeige unabhängig ein oder aus. − und + ändern das Tempo im bestätigten manuellen Modus sofort um 0,1 km/h; während eines Start- oder Stoppvorgangs sind sie gesperrt. Bei stehendem Band zeigt die linke Taste START, während des Startens und der Bewegung STOPP. Ein Klick auf die normale Statusanzeige bringt das App-Fenster nach vorn.", table: "UI"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var deviceProfile: some View {
        GroupBox(L10n.text("Geräteprofil", table: "UI")) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(L10n.text("Maximaltempo", table: "UI"))
                        .font(.headline)
                    Spacer()
                    Button(L10n.text("Neu auslesen", table: "UI")) {
                        bluetooth.refreshProfile()
                    }
                    .disabled(!bluetooth.isReady || bluetooth.maximumSpeedUpdateState.isUpdating)
                }

                if let profile = bluetooth.profile, let maximumSpeedTenths {
                    LabeledContent(L10n.text("Im WalkingPad gespeichert", table: "UI")) {
                        Text(formatSpeed(tenths: profile.maximumSpeedTenths))
                            .monospacedDigit()
                    }

                    HStack(spacing: 12) {
                        Button {
                            adjustMaximumSpeed(by: -1)
                        } label: {
                            Image(systemName: "minus")
                                .frame(width: 24)
                        }
                        .accessibilityLabel(L10n.text("Maximaltempo verringern", table: "UI"))
                        .disabled(maximumSpeedTenths <= 5 || bluetooth.maximumSpeedUpdateState.isUpdating)

                        Text(formatSpeed(tenths: maximumSpeedTenths))
                            .font(.title2.monospacedDigit().weight(.semibold))
                            .frame(minWidth: 110)

                        Button {
                            adjustMaximumSpeed(by: 1)
                        } label: {
                            Image(systemName: "plus")
                                .frame(width: 24)
                        }
                        .accessibilityLabel(L10n.text("Maximaltempo erhöhen", table: "UI"))
                        .disabled(maximumSpeedTenths >= 60 || bluetooth.maximumSpeedUpdateState.isUpdating)

                        Spacer()

                        Button(L10n.text("Festlegen", table: "UI")) {
                            showMaximumSpeedConfirmation = true
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSaveMaximumSpeed)
                    }

                    if maximumSpeedDraftIsDirty, !isBeltStopped {
                        Text(L10n.text("Zum Speichern das Band vollständig stoppen.", table: "UI"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    maximumSpeedUpdateFeedback

                    Divider()

                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                        profileRow(L10n.text("Starttempo", table: "UI"), formatSpeed(profile.startSpeedKilometersPerHour))
                        profileRow(L10n.text("Automatischer Start", table: "UI"), profile.automaticStart ? L10n.text("Aktiv", table: "UI") : L10n.text("Aus", table: "UI"))
                        profileRow(L10n.text("Empfindlichkeit", table: "UI"), sensitivityName(profile.sensitivity))
                        profileRow(L10n.text("Kindersicherung", table: "UI"), profile.childLock ? L10n.text("Aktiv", table: "UI") : L10n.text("Aus", table: "UI"))
                        profileRow(L10n.text("Einheit", table: "UI"), profile.usesMiles ? L10n.text("Meilen", table: "UI") : L10n.text("Kilometer", table: "UI"))
                    }
                } else {
                    Text(
                        bluetooth.isReady
                            ? L10n.text("Das Geräteprofil wird ausgelesen.", table: "UI")
                            : L10n.text("WalkingPad verbinden, um das Geräteprofil auszulesen.", table: "UI")
                    )
                    .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
    }

    @ViewBuilder
    private var maximumSpeedUpdateFeedback: some View {
        switch bluetooth.maximumSpeedUpdateState {
        case .idle:
            EmptyView()
        case .updating(let targetTenths):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.format("%@ wird gespeichert und zurückgelesen …", formatSpeed(tenths: targetTenths), table: "UI"))
            }
            .font(.caption)
        case .succeeded(let valueTenths):
            Label(
                L10n.format("Vom WalkingPad bestätigt: %@", formatSpeed(tenths: valueTenths), table: "UI"),
                systemImage: "checkmark.circle.fill"
            )
            .font(.caption)
            .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private var diagnostics: some View {
        GroupBox(L10n.text("BLE-Diagnose", table: "UI")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.text("GATT-Profil und die neuesten gesendeten und empfangenen Pakete", table: "UI"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text("Bericht kopieren", table: "UI")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(bluetooth.diagnosticReport, forType: .string)
                    }
                    Button(L10n.text("Leeren", table: "UI")) {
                        bluetooth.clearDiagnostics()
                    }
                }

                LabeledContent(L10n.text("BLE-Protokoll", table: "UI")) {
                    Text(AppMetadata.bleProtocol)
                        .font(.caption.monospaced())
                }
                if let identifier = bluetooth.rememberedDeviceIdentifier {
                    LabeledContent(L10n.text("CoreBluetooth-ID", table: "UI")) {
                        Text(identifier.uuidString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                if let profile = bluetooth.profile {
                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                        profileRow(L10n.text("Zielart", table: "UI"), goalTypeDescription(profile.goalType))
                        profileRow(L10n.text("Zielwert (roh)", table: "UI"), profile.goalValue.formatted())
                        profileRow(L10n.text("Kalibrierzustand (roh)", table: "UI"),
                                   L10n.format("%d – Bedeutung noch ungeklärt", Int(profile.calibrationState), table: "UI"))
                        profileRow(L10n.text("Aktive Pad-Anzeigen", table: "UI"), displayMaskDescription(profile.displayMask))
                    }
                    Text(L10n.text("Zielwert und Kalibrierzustand werden bewusst unverändert aus dem Geräteprofil angezeigt, weil ihre Einheit beziehungsweise Semantik bei dieser Firmware noch nicht bestätigt ist.", table: "UI"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                liveDiagnostics

                Divider()

                if bluetooth.gattProfile.isEmpty {
                    Text(L10n.text("Noch kein GATT-Profil ermittelt.", table: "UI"))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("GATT-Profil", table: "UI"))
                            .font(.caption.weight(.semibold))
                        ForEach(Array(bluetooth.gattProfile.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }

                HStack {
                    Text(L10n.text("BLE-Pakete", table: "UI"))
                        .font(.headline)
                    Spacer()
                    Text(L10n.text("Neueste zuerst", table: "UI"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if bluetooth.packetLog.isEmpty {
                    Text(L10n.text("Noch keine BLE-Pakete empfangen.", table: "UI"))
                        .foregroundStyle(.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(bluetooth.packetLog.prefix(30)) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.direction.symbol)
                                    .font(.headline.monospaced())
                                    .foregroundStyle(entry.direction == .sent ? .blue : .green)
                                Text(entry.label)
                                    .frame(width: 150, alignment: .leading)
                                Text(entry.hex)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private var liveDiagnostics: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("Live-Werte", table: "UI"))
                .font(.headline)

            if bluetooth.hasFreshStatus, let status = bluetooth.status {
                Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 6) {
                    profileRow(
                        L10n.text("Bandzustand", table: "UI"),
                        beltStateDescription(status.beltState, speed: status.speedKilometersPerHour)
                    )
                    profileRow(L10n.text("Letzte Fernbedienungstaste", table: "UI"), remoteButtonDescription(status.remoteButton))
                }
            } else {
                Text(L10n.text("Noch kein Live-Status empfangen.", table: "UI"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var isBeltStopped: Bool {
        bluetooth.shouldOfferStart
    }

    private var canSaveMaximumSpeed: Bool {
        maximumSpeedDraftIsDirty
            && bluetooth.isReady
            && isBeltStopped
            && !bluetooth.maximumSpeedUpdateState.isUpdating
    }

    private var maximumSpeedConfirmationTitle: String {
        guard let maximumSpeedTenths else { return L10n.text("Maximaltempo speichern?", table: "UI") }
        return L10n.format("Maximaltempo auf %@ setzen?", formatSpeed(tenths: maximumSpeedTenths), table: "UI")
    }

    private func seedMaximumSpeedIfNeeded() {
        guard maximumSpeedTenths == nil, let profile = bluetooth.profile else { return }
        maximumSpeedTenths = profile.maximumSpeedTenths
    }

    private func adjustMaximumSpeed(by delta: Int) {
        guard let maximumSpeedTenths else { return }
        self.maximumSpeedTenths = min(60, max(5, maximumSpeedTenths + delta))
        maximumSpeedDraftIsDirty = self.maximumSpeedTenths != bluetooth.profile?.maximumSpeedTenths
    }

    private func formatSpeed(tenths: Int) -> String {
        L10n.format("%.1f km/h", Double(tenths) / 10, table: "UI")
    }

    private func formatSpeed(_ speed: Double) -> String {
        L10n.format("%.1f km/h", speed, table: "UI")
    }

    private func sensitivityName(_ value: UInt8) -> String {
        switch value {
        case 1: L10n.text("Hoch", table: "UI")
        case 2: L10n.text("Mittel", table: "UI")
        case 3: L10n.text("Niedrig", table: "UI")
        default: L10n.format("Wert %d", Int(value), table: "UI")
        }
    }

    private func goalTypeDescription(_ value: UInt8) -> String {
        switch value {
        case 0: L10n.text("Kein Ziel (Typ 0)", table: "UI")
        case 1: L10n.text("Strecke (Typ 1)", table: "UI")
        case 2: L10n.text("Kalorien (Typ 2)", table: "UI")
        case 3: L10n.text("Zeit (Typ 3)", table: "UI")
        default: L10n.format("Unbekannt (Typ %d)", Int(value), table: "UI")
        }
    }

    private func displayMaskDescription(_ mask: UInt8) -> String {
        let fields: [(bit: UInt8, name: String)] = [
            (0x01, L10n.text("Zeit", table: "UI")),
            (0x02, L10n.text("Tempo", table: "UI")),
            (0x04, L10n.text("Strecke", table: "UI")),
            (0x08, L10n.text("Kalorien", table: "UI")),
            (0x10, L10n.text("Schritte", table: "UI"))
        ]
        var names = fields.compactMap { mask & $0.bit == 0 ? nil : $0.name }
        let unknownBits = mask & ~UInt8(0x1F)
        if unknownBits != 0 {
            names.append(L10n.format("unbekannte Bits 0x%02X", Int(unknownBits), table: "UI"))
        }
        let active = names.isEmpty ? L10n.text("Keine", table: "UI") : names.joined(separator: ", ")
        return L10n.format("%@ (Maske %@)", active, String(format: "0x%02X", mask), table: "UI")
    }

    private func beltStateDescription(_ value: UInt8, speed: Double) -> String {
        let movement = speed > 0 ? L10n.text("Band bewegt sich", table: "UI") : L10n.text("Band steht", table: "UI")
        return L10n.format("%@ · Rohwert %d", movement, Int(value), table: "UI")
    }

    private func remoteButtonDescription(_ value: UInt8) -> String {
        switch value {
        case 0: L10n.text("Keine Taste (0)", table: "UI")
        case 2: L10n.text("+ / schneller (2)", table: "UI")
        case 3: L10n.text("STOPP (3)", table: "UI")
        case 4: L10n.text("− / langsamer (4)", table: "UI")
        default: L10n.format("Unbekannt (Rohwert %d)", Int(value), table: "UI")
        }
    }

    private func profileRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value)
                .monospacedDigit()
        }
    }
}
