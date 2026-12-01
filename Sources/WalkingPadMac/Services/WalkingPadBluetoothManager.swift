import Combine
import CoreBluetooth
import Foundation
import WalkingPadCore

@MainActor
final class WalkingPadBluetoothManager: NSObject, ObservableObject {
    let dailyDistanceStore = DailyDistanceStore()

    @Published private(set) var connectionState: ConnectionState = .idle
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var status: WalkingPadStatus?
    @Published private(set) var hasFreshStatus = false
    @Published private(set) var profile: WalkingPadProfile?
    @Published private(set) var maximumSpeedUpdateState: MaximumSpeedUpdateState = .idle
    @Published private(set) var modeUpdateState: ModeUpdateState = .idle
    @Published private(set) var lastCommandedSpeed: Double?
    @Published private(set) var pendingSpeedTarget: Double?
    @Published private(set) var manualTargetSpeed: Double = 1.0
    @Published private(set) var manualRampMinutes = 3
    @Published private(set) var activeRampTargetSpeed: Double?
    @Published private(set) var preferredStartMode = WalkingPadMode.manual
    @Published private(set) var isStartPending = false
    @Published private(set) var isStopPending = false
    @Published private(set) var packetLog: [PacketLogEntry] = []
    @Published private(set) var gattProfile: [String] = []
    @Published private(set) var isReady = false
    @Published private(set) var remembersLastDevice = true
    @Published private(set) var rememberedDeviceIdentifier: UUID?
    @Published private(set) var rememberedDeviceName: String?

    private let controlServiceUUIDs = [CBUUID(string: "FE00"), CBUUID(string: "FEE7")]
    private let notifyUUID = CBUUID(string: "FE01")
    private let writeUUID = CBUUID(string: "FE02")
    private let minimumCommandInterval: TimeInterval = 0.72
    private let modeToStartInterval: TimeInterval = 1.5
    private let linkConnectionTimeout: TimeInterval = 30
    private let gattReadinessTimeout: TimeInterval = 15
    // The timer itself runs every second. A missing response is therefore
    // retried on the next tick instead of starving the manual ramp of status.
    private let statusResponseTimeout: TimeInterval = 0.9
    private let statusFailureLimit = 3
    private let statusFallbackSuccessesBeforeReprobe = 5
    private let preferences = UserDefaults.standard

    static let minimumManualRampMinutes = 1
    static let maximumManualRampMinutes = 30

    private enum PreferenceKey {
        static let remembersLastDevice = "walkingPad.remembersLastDevice"
        static let peripheralIdentifier = "walkingPad.peripheralIdentifier"
        static let peripheralName = "walkingPad.peripheralName"
        static let manualTargetTenths = "walkingPad.manualTargetTenths"
        static let manualRampMinutes = "walkingPad.manualRampMinutes"
        static let preferredStartMode = "walkingPad.preferredStartMode"
    }

    private var centralManager: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var notifyCharacteristic: CBCharacteristic?
    private var writeCharacteristic: CBCharacteristic?
    private var activeServiceObjects: Set<ObjectIdentifier> = []
    private var pollingTimer: Timer?
    private var pendingServiceDiscovery: Set<CBUUID> = []
    private var lastCommandUptime: TimeInterval = 0
    private var commandQueue: [QueuedCommand] = []
    private var scheduledCommand: QueuedCommand?
    private var scheduledWorkItem: DispatchWorkItem?
    private var didAttemptRememberedConnectionThisPowerCycle = false
    private var automaticConnectionTimeoutWorkItem: DispatchWorkItem?
    private var reconnectWorkItem: DispatchWorkItem?
    private var connectionAttemptGeneration: UInt64 = 0
    private var pendingMaximumSpeedTenths: Int?
    private var profileVerificationWorkItem: DispatchWorkItem?
    private var didRetryProfileVerification = false
    private var pendingMode: WalkingPadMode?
    private var modeVerificationWorkItem: DispatchWorkItem?
    private var pendingStartContext: PendingStartContext?
    private var waitingManualRampPlan: WalkingPadSpeedRampPlan?
    private var activeManualRampPlan: WalkingPadSpeedRampPlan?
    private var activeManualRampStartedAt: TimeInterval?
    private var lastRampSpeedTenths: Int?
    private var rampSessionIdentifier: UUID?
    private var rampWorkItem: DispatchWorkItem?
    private var startVerificationWorkItem: DispatchWorkItem?
    private var lastStatusUptime: TimeInterval?
    private var statusExpiryWorkItem: DispatchWorkItem?
    private var statusPollSentUptime: TimeInterval?
    private var statusWriteTransport = StatusWriteTransport.probingWithoutResponse
    private var statusPollCanBeAttributed = false
    private var pendingNonPollingA2Responses = 0
    private var consecutiveStatusPollTimeouts = 0
    private var statusFallbackSuccessCount = 0
    private var needsInitialProfileRequest = false
    private var hasWrittenStartCommand = false
    private var hasWrittenStopCommand = false
    private var didLogExpectedWriteResponseError = false
    private var speedTargetState = WalkingPadSpeedTargetState()
    private var controlCommandLog: [PacketLogEntry] = []
    private var responseFrameAssembler = WalkingPadFrameAssembler()

    override init() {
        if preferences.object(forKey: PreferenceKey.remembersLastDevice) != nil {
            remembersLastDevice = preferences.bool(forKey: PreferenceKey.remembersLastDevice)
        }
        if let identifier = preferences.string(forKey: PreferenceKey.peripheralIdentifier) {
            rememberedDeviceIdentifier = UUID(uuidString: identifier)
        }
        rememberedDeviceName = preferences.string(forKey: PreferenceKey.peripheralName)
        if preferences.object(forKey: PreferenceKey.manualTargetTenths) != nil {
            let savedTenths = preferences.integer(forKey: PreferenceKey.manualTargetTenths)
            let tenths = min(
                WalkingPadSpeedControlState.maximumTenths,
                max(WalkingPadSpeedControlState.minimumTenths, savedTenths)
            )
            manualTargetSpeed = Double(tenths) / 10
        }
        if preferences.object(forKey: PreferenceKey.manualRampMinutes) != nil {
            manualRampMinutes = min(
                Self.maximumManualRampMinutes,
                max(Self.minimumManualRampMinutes, preferences.integer(forKey: PreferenceKey.manualRampMinutes))
            )
        }
        if preferences.object(forKey: PreferenceKey.preferredStartMode) != nil,
           let savedMode = WalkingPadMode(
               rawValue: UInt8(clamping: preferences.integer(forKey: PreferenceKey.preferredStartMode))
           ),
           savedMode != .standby {
            preferredStartMode = savedMode
        }

        super.init()
        centralManager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: true]
        )
    }

    deinit {
        pollingTimer?.invalidate()
        statusExpiryWorkItem?.cancel()
        automaticConnectionTimeoutWorkItem?.cancel()
        reconnectWorkItem?.cancel()
        profileVerificationWorkItem?.cancel()
        modeVerificationWorkItem?.cancel()
        rampWorkItem?.cancel()
        startVerificationWorkItem?.cancel()
    }

    var canStartScanning: Bool {
        WalkingPadLinkPolicy.canSelectDevice(
            poweredOn: centralManager?.state == .poweredOn,
            hasActivePeripheral: connectedPeripheral != nil
        )
    }

    func startScanning() {
        guard canStartScanning, connectionState != .scanning else { return }
        didAttemptRememberedConnectionThisPowerCycle = true
        devices.removeAll()
        connectionState = .scanning
        centralManager.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    func stopScanning() {
        centralManager.stopScan()
        if connectionState == .scanning {
            connectionState = .idle
        }
    }

    func connect(to device: DiscoveredDevice) {
        guard canStartScanning else { return }
        didAttemptRememberedConnectionThisPowerCycle = true
        connect(
            to: device.peripheral,
            displayName: device.name,
            rssi: device.rssi
        )
    }

    func disconnect() {
        disconnect(resetState: true)
    }

    var canReconnectRememberedDevice: Bool {
        guard
            !isReady,
            rememberedDeviceIdentifier != nil,
            connectedPeripheral == nil,
            centralManager?.state == .poweredOn
        else { return false }

        switch connectionState {
        case .disconnected, .failed:
            return true
        default:
            return false
        }
    }

    func reconnectRememberedDevice() {
        guard centralManager.state == .poweredOn else {
            updateBluetoothState(centralManager.state)
            return
        }
        guard connectedPeripheral == nil else { return }
        guard let identifier = rememberedDeviceIdentifier else {
            connectionState = .failed(L10n.text("Es ist kein WalkingPad für die Wiederverbindung gespeichert.", table: "Bluetooth"))
            return
        }

        didAttemptRememberedConnectionThisPowerCycle = true
        let peripherals = centralManager.retrievePeripherals(withIdentifiers: [identifier])
        guard let peripheral = peripherals.first else {
            connectionState = .failed(
                L10n.text("Das gespeicherte WalkingPad ist macOS nicht mehr bekannt. Bitte erneut suchen und verbinden.", table: "Bluetooth")
            )
            return
        }

        connect(
            to: peripheral,
            displayName: rememberedDeviceName ?? displayName(for: peripheral),
            rssi: nil
        )
    }

    var shouldOfferStart: Bool {
        isReady
            && isBeltDefinitelyStopped
            && !isStartPending
            && !isStopPending
    }

    func startBelt(
        in mode: WalkingPadMode,
        manualTargetSpeed requestedManualTarget: Double? = nil
    ) {
        guard shouldOfferStart, !modeUpdateState.isUpdating, mode != .standby else { return }

        cancelPendingModeChange(resetState: false)
        cancelStartAndManualRamp(clearPendingSpeed: true)
        rememberPreferredStartMode(mode)

        let rampPlan: WalkingPadSpeedRampPlan?
        if mode == .manual {
            let target = setManualTargetSpeed(requestedManualTarget ?? manualTargetSpeed)
            do {
                rampPlan = try WalkingPadSpeedRampPlan(
                    targetTenths: Int((target * 10).rounded()),
                    durationMilliseconds: manualRampMinutes * 60_000,
                    maximumTenths: effectiveMaximumSpeedTenths
                )
            } catch {
                connectionState = .failed(error.localizedDescription)
                return
            }
        } else {
            rampPlan = nil
        }

        let context = PendingStartContext(mode: mode, rampPlan: rampPlan)
        pendingStartContext = context
        activeRampTargetSpeed = rampPlan.map { Double($0.targetTenths) / 10 }
        hasWrittenStartCommand = false
        isStartPending = true

        if status?.mode == mode {
            modeUpdateState = .succeeded(mode)
            prepareStart(using: context, afterModeChange: false)
        } else {
            beginModeChange(mode)
        }
    }

    func stopBelt() {
        guard isReady else { return }

        isStopPending = true
        hasWrittenStopCommand = false
        cancelStartAndManualRamp(clearPendingSpeed: true)
        cancelPendingModeChange(resetState: true)
        commandQueue.removeAll()
        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
        scheduledCommand = nil
        enqueue(
            WalkingPadCommand.stop,
            label: L10n.text("STOPP", table: "Bluetooth"),
            urgent: true,
            minimumInterval: 0,
            stopsBelt: true
        )
    }

    @discardableResult
    func setSpeed(_ speed: Double) -> Bool {
        guard isReady, statusIsCurrent, !isStartPending, !isStopPending else { return false }
        guard status?.mode == .manual, !modeUpdateState.isUpdating else {
            modeUpdateState = .failed(
                requested: .manual,
                message: L10n.text("Tempoänderungen wirken erst, nachdem das WalkingPad den manuellen Modus bestätigt hat.", table: "Bluetooth")
            )
            return false
        }
        if isBeltDefinitelyStopped {
            _ = setManualTargetSpeed(speed)
            return true
        }
        guard status?.isRunning == true else { return false }
        cancelManualRamp(clearPendingSpeed: true)
        let target = setManualTargetSpeed(speed)
        do {
            return try enqueueSpeedCommand(
                tenths: Int((target * 10).rounded()),
                label: L10n.format("Tempo %.1f km/h", target, table: "Bluetooth"),
                isRampSpeed: false
            )
        } catch {
            connectionState = .failed(error.localizedDescription)
            return false
        }
    }

    /// Adjusts from the newest local target while BLE status is still catching up.
    /// This makes rapid repeated menu-bar and dashboard clicks cumulative.
    @discardableResult
    func adjustSpeed(by steps: Int) -> Double? {
        guard steps != 0,
              isReady,
              statusIsCurrent,
              !isStartPending,
              !isStopPending,
              let status,
              status.mode == .manual,
              !modeUpdateState.isUpdating
        else { return nil }

        if isBeltDefinitelyStopped { return adjustManualTargetSpeed(by: steps) }
        guard status.isRunning else { return nil }
        let wasRamping = activeManualRampPlan != nil
            || waitingManualRampPlan != nil
        cancelManualRamp(clearPendingSpeed: wasRamping)
        guard let targetTenths = speedTargetState.proposedTargetTenths(
            actualSpeed: status.speedKilometersPerHour,
            steps: steps,
            maximumTenths: effectiveMaximumSpeedTenths
        ) else { return nil }

        let target = Double(targetTenths) / 10
        return setSpeed(target) ? target : nil
    }

    @discardableResult
    func setManualTargetSpeed(_ speed: Double) -> Double {
        let finiteSpeed = speed.isFinite
            ? speed
            : WalkingPadSpeedControlState.minimumSpeed
        let tenths = min(
            effectiveMaximumSpeedTenths,
            max(
                WalkingPadSpeedControlState.minimumTenths,
                Int((finiteSpeed * 10).rounded())
            )
        )
        let normalized = Double(tenths) / 10
        if manualTargetSpeed != normalized {
            manualTargetSpeed = normalized
        }
        preferences.set(tenths, forKey: PreferenceKey.manualTargetTenths)
        return normalized
    }

    @discardableResult
    func adjustManualTargetSpeed(by steps: Int) -> Double? {
        guard steps != 0 else { return nil }
        let currentTenths = Int((manualTargetSpeed * 10).rounded())
        guard let targetTenths = WalkingPadSpeedTargetState.adjustedStartTargetTenths(
            currentTenths, by: steps, maximumTenths: effectiveMaximumSpeedTenths
        ) else { return nil }
        return setManualTargetSpeed(Double(targetTenths) / 10)
    }

    func adjustManualRampMinutes(by steps: Int) {
        guard steps != 0 else { return }
        let adjusted = min(
            Self.maximumManualRampMinutes,
            max(Self.minimumManualRampMinutes, manualRampMinutes + steps)
        )
        guard adjusted != manualRampMinutes else { return }
        manualRampMinutes = adjusted
        preferences.set(adjusted, forKey: PreferenceKey.manualRampMinutes)
    }

    func refreshProfile() {
        guard isReady else { return }
        if !maximumSpeedUpdateState.isUpdating {
            maximumSpeedUpdateState = .idle
        }
        enqueue(WalkingPadCommand.profile, label: L10n.text("Geräteprofil", table: "Bluetooth"))
    }

    func setMaximumSpeed(_ speed: Double) {
        guard isReady else {
            maximumSpeedUpdateState = .failed(L10n.text("Das WalkingPad ist nicht verbunden.", table: "Bluetooth"))
            return
        }
        guard isBeltDefinitelyStopped,
              !isStartPending,
              !isStopPending,
              activeManualRampPlan == nil
        else {
            maximumSpeedUpdateState = .failed(L10n.text("Das Band muss zum Speichern vollständig stillstehen.", table: "Bluetooth"))
            return
        }
        guard !maximumSpeedUpdateState.isUpdating else { return }

        do {
            let packet = try WalkingPadCommand.setMaximumSpeed(kilometersPerHour: speed)
            let tenths = Int((speed * 10).rounded())

            commandQueue.removeAll(where: \.isPolling)
            pendingMaximumSpeedTenths = tenths
            didRetryProfileVerification = false
            maximumSpeedUpdateState = .updating(targetTenths: tenths)
            enqueue(packet, label: L10n.format("Maximaltempo %.1f km/h", speed, table: "Bluetooth"), condition: .stoppedForProfile)
            enqueue(WalkingPadCommand.profile, label: L10n.text("Geräteprofil prüfen", table: "Bluetooth"))
            scheduleProfileVerification(for: tenths)
        } catch {
            maximumSpeedUpdateState = .failed(error.localizedDescription)
        }
    }

    func setRemembersLastDevice(_ enabled: Bool) {
        remembersLastDevice = enabled
        preferences.set(enabled, forKey: PreferenceKey.remembersLastDevice)

        if enabled, isReady, let peripheral = connectedPeripheral {
            remember(peripheral)
        } else if !enabled {
            clearRememberedDevice()
        }
    }

    func forgetRememberedDevice() {
        remembersLastDevice = false
        preferences.set(false, forKey: PreferenceKey.remembersLastDevice)
        clearRememberedDevice()
    }

    func setMode(_ mode: WalkingPadMode) {
        guard isReady, !isStartPending, !isStopPending else { return }

        cancelStartAndManualRamp(clearPendingSpeed: true)
        if mode != .standby {
            rememberPreferredStartMode(mode)
        }

        if status?.mode == mode {
            cancelPendingModeChange(resetState: false)
            modeUpdateState = .succeeded(mode)
            return
        }

        beginModeChange(mode)
    }

    func clearDiagnostics() {
        packetLog.removeAll()
        controlCommandLog.removeAll()
        gattProfile.removeAll()
    }

    var diagnosticReport: String {
        let profileDetails = gattProfile.joined(separator: "\n")
        let packets = packetLog.prefix(20).map {
            "\($0.direction.symbol) \($0.label): \($0.hex)"
        }.joined(separator: "\n")
        let controlPackets = controlCommandLog.prefix(12).map {
            "\($0.direction.symbol) \($0.label): \($0.hex)"
        }.joined(separator: "\n")
        let speedDetails = """
        \(L10n.text("Bandzustand (roh)", table: "Bluetooth")): \(status.map { String($0.beltState) } ?? "–")
        \(L10n.text("Letzte Fernbedienungstaste (roh)", table: "Bluetooth")): \(status.map { String($0.remoteButton) } ?? "–")
        \(L10n.text("Vom Pad gemeldeter Modus", table: "Bluetooth")): \(status?.mode?.displayName ?? "–")
        \(L10n.text("Letzter Modusauftrag", table: "Bluetooth")): \(modeUpdateDescription)
        \(L10n.text("Letzter gesendeter Tempo-Befehl", table: "Bluetooth")): \(formattedSpeed(lastCommandedSpeed))
        \(L10n.text("Vom Pad gemeldeter App-Tempo-Wert", table: "Bluetooth")): \(formattedSpeed(status?.requestedSpeed))
        \(L10n.text("Tatsächliches Tempo", table: "Bluetooth")): \(formattedSpeed(status?.speedKilometersPerHour))
        \(L10n.text("Gespeichertes Maximaltempo", table: "Bluetooth")): \(formattedSpeed(profile?.maximumSpeedKilometersPerHour))
        \(L10n.text("Automatik-Empfindlichkeit", table: "Bluetooth")): \(formattedSensitivity(profile?.sensitivity))
        \(L10n.text("Manuelles Zieltempo", table: "Bluetooth")): \(formattedSpeed(manualTargetSpeed))
        \(L10n.text("Manuelle Hochlaufzeit", table: "Bluetooth")): \(L10n.format("%d min", manualRampMinutes, table: "Bluetooth"))
        \(L10n.text("Anlauframpe", table: "Bluetooth")): \(manualRampStateDescription)
        \(L10n.text("Statusabfrage", table: "Bluetooth")): \(statusWriteTransport.description)
        """
        let deviceProfileDetails: String
        if let profile {
            deviceProfileDetails = """
            \(L10n.text("Zielart (roh)", table: "Bluetooth")): \(profile.goalType)
            \(L10n.text("Zielwert (roh)", table: "Bluetooth")): \(profile.goalValue)
            \(L10n.text("Kalibrierzustand (roh)", table: "Bluetooth")): \(profile.calibrationState)
            \(L10n.text("Starttempo", table: "Bluetooth")): \(formattedSpeed(profile.startSpeedKilometersPerHour))
            \(L10n.text("Automatischer Start", table: "Bluetooth")): \(profile.automaticStart ? L10n.text("aktiv", table: "Bluetooth") : L10n.text("aus", table: "Bluetooth"))
            \(L10n.text("Displaymaske", table: "Bluetooth")): \(String(format: "0x%02X", profile.displayMask))
            \(L10n.text("Kindersicherung", table: "Bluetooth")): \(profile.childLock ? L10n.text("aktiv", table: "Bluetooth") : L10n.text("aus", table: "Bluetooth"))
            \(L10n.text("Einheit", table: "Bluetooth")): \(profile.usesMiles ? L10n.text("Meilen", table: "Bluetooth") : L10n.text("Kilometer", table: "Bluetooth"))
            """
        } else {
            deviceProfileDetails = L10n.text("Noch nicht empfangen.", table: "Bluetooth")
        }
        return """
        \(L10n.text("WalkingPad macOS Diagnose", table: "Bluetooth"))
        \(L10n.text("App-Version", table: "Bluetooth")): \(AppMetadata.version)
        \(L10n.text("Status", table: "Bluetooth")): \(connectionState.title)
        \(L10n.text("Detail", table: "Bluetooth")): \(connectionState.detail ?? "–")

        \(L10n.text("GATT-Profil", table: "Bluetooth"))
        \(profileDetails.isEmpty ? L10n.text("Noch nicht ermittelt.", table: "Bluetooth") : profileDetails)

        \(L10n.text("Geschwindigkeitsdiagnose", table: "Bluetooth"))
        \(speedDetails)

        \(L10n.text("Geräteprofil", table: "Bluetooth"))
        \(deviceProfileDetails)

        \(L10n.text("Steuerbefehle", table: "Bluetooth"))
        \(controlPackets.isEmpty ? L10n.text("Noch keine Steuerbefehle gesendet.", table: "Bluetooth") : controlPackets)

        \(L10n.text("BLE-Pakete (neueste zuerst)", table: "Bluetooth"))
        \(packets.isEmpty ? L10n.text("Noch keine Pakete.", table: "Bluetooth") : packets)
        """
    }

    private func connect(
        to peripheral: CBPeripheral,
        displayName name: String,
        rssi: Int?
    ) {
        guard canStartScanning else { return }
        centralManager.stopScan()

        gattProfile = [
            L10n.format("Gerät: %@", name, table: "Bluetooth"),
            L10n.format("CoreBluetooth-ID: %@", peripheral.identifier.uuidString, table: "Bluetooth"),
            rssi.map { L10n.format("Signalstärke: %d dBm", $0, table: "Bluetooth") }
                ?? L10n.text("Quelle: gespeicherte CoreBluetooth-Verbindung", table: "Bluetooth")
        ]
        connectedPeripheral = peripheral
        peripheral.delegate = self
        connectionState = .connecting(name)
        connectionAttemptGeneration &+= 1
        centralManager.connect(peripheral, options: nil)

        scheduleConnectionTimeout(
            for: peripheral,
            after: linkConnectionTimeout,
            failureMessage: L10n.format("Das Gerät %@ ist nicht erreichbar. Bitte einschalten und erneut verbinden.", name, table: "Bluetooth")
        )
    }

    private func failCurrentConnection(_ message: String, for peripheral: CBPeripheral) {
        guard connectedPeripheral === peripheral else { return }
        disconnect(resetState: false)
        connectionState = .failed(message)
    }

    private func attemptRememberedConnectionIfNeeded() {
        guard !didAttemptRememberedConnectionThisPowerCycle else { return }
        didAttemptRememberedConnectionThisPowerCycle = true

        guard
            remembersLastDevice,
            let identifier = rememberedDeviceIdentifier,
            connectedPeripheral == nil
        else { return }

        let peripherals = centralManager.retrievePeripherals(withIdentifiers: [identifier])
        guard let peripheral = peripherals.first else {
            connectionState = .failed(
                L10n.text("Das gespeicherte WalkingPad ist macOS nicht mehr bekannt. Bitte erneut suchen und verbinden.", table: "Bluetooth")
            )
            return
        }

        connect(
            to: peripheral,
            displayName: rememberedDeviceName ?? displayName(for: peripheral),
            rssi: nil
        )
    }

    private func scheduleConnectionTimeout(
        for peripheral: CBPeripheral,
        after timeout: TimeInterval,
        failureMessage: String
    ) {
        automaticConnectionTimeoutWorkItem?.cancel()
        let identifier = peripheral.identifier
        let generation = connectionAttemptGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.connectionAttemptGeneration == generation,
                  self.connectedPeripheral?.identifier == identifier,
                  !self.isReady
            else { return }

            self.automaticConnectionTimeoutWorkItem = nil
            self.disconnect(resetState: false)
            self.connectionState = .failed(failureMessage)
        }
        automaticConnectionTimeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: workItem)
    }

    private func reconnectAfterUnexpectedDisconnect(
        _ peripheral: CBPeripheral,
        error: Error?
    ) {
        guard connectedPeripheral === peripheral else { return }
        let name = displayName(for: peripheral)

        resetRuntimeForLinkInterruption()
        connectedPeripheral = peripheral
        peripheral.delegate = self
        connectionState = .connecting(name)
        connectionAttemptGeneration &+= 1
        let generation = connectionAttemptGeneration
        let reason = error?.localizedDescription ?? L10n.text("Verbindung unerwartet getrennt", table: "Bluetooth")
        gattProfile.append(L10n.format("Verbindung unterbrochen (%@) – App verbindet erneut", reason, table: "Bluetooth"))

        guard centralManager.state == .poweredOn else {
            peripheral.delegate = nil
            connectedPeripheral = nil
            connectionState = .failed(L10n.text("Bluetooth ist für die Wiederverbindung nicht verfügbar.", table: "Bluetooth"))
            return
        }

        let identifier = peripheral.identifier
        let workItem = DispatchWorkItem { [weak self, weak peripheral] in
            guard let self,
                  let peripheral,
                  self.connectionAttemptGeneration == generation,
                  self.connectedPeripheral === peripheral,
                  peripheral.identifier == identifier,
                  !self.isReady,
                  self.centralManager.state == .poweredOn
            else { return }

            self.reconnectWorkItem = nil
            self.centralManager.connect(peripheral, options: nil)
            self.scheduleConnectionTimeout(
                for: peripheral,
                after: self.linkConnectionTimeout,
                failureMessage: L10n.format("Das Gerät %@ ist nicht erreichbar. Bitte einschalten und erneut verbinden.", name, table: "Bluetooth")
            )
        }
        reconnectWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: workItem)
    }

    private func remember(_ peripheral: CBPeripheral) {
        guard remembersLastDevice else { return }

        let name = displayName(for: peripheral)
        rememberedDeviceIdentifier = peripheral.identifier
        rememberedDeviceName = name
        preferences.set(peripheral.identifier.uuidString, forKey: PreferenceKey.peripheralIdentifier)
        preferences.set(name, forKey: PreferenceKey.peripheralName)
    }

    private func clearRememberedDevice() {
        rememberedDeviceIdentifier = nil
        rememberedDeviceName = nil
        preferences.removeObject(forKey: PreferenceKey.peripheralIdentifier)
        preferences.removeObject(forKey: PreferenceKey.peripheralName)
    }

    var effectiveMaximumSpeedTenths: Int {
        min(
            WalkingPadSpeedControlState.maximumTenths,
            max(
                WalkingPadSpeedControlState.minimumTenths,
                profile?.maximumSpeedTenths ?? WalkingPadSpeedControlState.maximumTenths
            )
        )
    }

    private var statusIsCurrent: Bool {
        WalkingPadLinkPolicy.hasFreshStatus(lastStatusUptime: lastStatusUptime, now: ProcessInfo.processInfo.systemUptime)
    }

    var isBeltDefinitelyStopped: Bool {
        WalkingPadLinkPolicy.isDefinitelyStopped(status, lastStatusUptime: lastStatusUptime, now: ProcessInfo.processInfo.systemUptime)
    }

    /// Only a validated A2 frame renews this deadline; ATT activity does not
    /// prove that the last belt state is still current.
    private func receivedFreshStatus(at uptime: TimeInterval) {
        // The main queue may resume after a pause with a new A2 already
        // waiting ahead of the expiry callback. Don't revive old commands.
        if hasFreshStatus && !WalkingPadLinkPolicy.hasFreshStatus(lastStatusUptime: lastStatusUptime, now: uptime) {
            expireStatus()
        }
        lastStatusUptime = uptime
        if !hasFreshStatus { hasFreshStatus = true }
        statusExpiryWorkItem?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, self.lastStatusUptime == uptime, !self.statusIsCurrent else { return }
            self.statusExpiryWorkItem = nil
            self.expireStatus()
        }
        statusExpiryWorkItem = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + WalkingPadLinkPolicy.statusLifetime, execute: expiry)
    }

    private func expireStatus() {
        hasFreshStatus = false
        if isStartPending && !hasWrittenStartCommand {
            cancelStartAndManualRamp(clearPendingSpeed: true)
        } else {
            cancelManualRamp(clearPendingSpeed: true)
        }
        coalesceUnwrittenSpeedCommands()
        processNextCommand()
    }

    private func rememberPreferredStartMode(_ mode: WalkingPadMode) {
        guard mode != .standby else { return }
        if preferredStartMode != mode {
            preferredStartMode = mode
        }
        preferences.set(Int(mode.rawValue), forKey: PreferenceKey.preferredStartMode)
    }

    private func prepareStart(
        using context: PendingStartContext,
        afterModeChange: Bool
    ) {
        guard isReady, isStartPending, !isStopPending else { return }
        guard pendingStartContext?.mode == context.mode else { return }
        guard isBeltDefinitelyStopped else {
            cancelStartAndManualRamp(clearPendingSpeed: true)
            return
        }

        pendingStartContext = nil
        if let rampPlan = context.rampPlan {
            do {
                _ = try enqueueSpeedCommand(
                    tenths: rampPlan.startTenths,
                    label: L10n.format("Anlauframpe Start %.1f km/h", Double(rampPlan.startTenths) / 10, table: "Bluetooth"),
                    isRampSpeed: true,
                    beforeStart: true
                )
            } catch {
                cancelStartAndManualRamp(clearPendingSpeed: true)
                connectionState = .failed(error.localizedDescription)
                return
            }
        }

        let label = afterModeChange
            ? L10n.format("Start nach bestätigtem Modus %@", context.mode.displayName, table: "Bluetooth")
            : L10n.text("Start", table: "Bluetooth")
        enqueue(
            WalkingPadCommand.start,
            label: label,
            minimumInterval: context.rampPlan == nil && !afterModeChange
                ? minimumCommandInterval
                : modeToStartInterval,
            startsBelt: true,
            rampPlan: context.rampPlan,
            condition: .stoppedForStart(expectedMode: context.mode)
        )
    }

    private func scheduleStartVerification() {
        startVerificationWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isStartPending else { return }
            self.startVerificationWorkItem = nil
            self.isStartPending = false
            self.hasWrittenStartCommand = false
            self.waitingManualRampPlan = nil
            self.activeRampTargetSpeed = nil
            if self.isReady {
                self.enqueue(WalkingPadCommand.status, label: L10n.text("Start prüfen", table: "Bluetooth"), isPolling: true)
            }
        }
        startVerificationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: workItem)
    }

    private func updateBeltControlState(with status: WalkingPadStatus, remoteOverride: Bool) {
        if let mode = status.mode, mode != .standby {
            rememberPreferredStartMode(mode)
        }

        let definitelyStopped = status.speedKilometersPerHour == 0
            && (status.beltState == 0 || status.beltState == 5)

        if isStopPending, hasWrittenStopCommand, definitelyStopped {
            isStopPending = false
            hasWrittenStopCommand = false
        }

        if isStartPending, status.isRunning {
            guard hasWrittenStartCommand else {
                // The belt was started outside this pending app request. Drop
                // the still-unwritten START instead of replaying it later.
                cancelStartAndManualRamp(clearPendingSpeed: true)
                return
            }
            isStartPending = false
            hasWrittenStartCommand = false
            startVerificationWorkItem?.cancel()
            startVerificationWorkItem = nil
            if let plan = waitingManualRampPlan, status.mode == .manual {
                do {
                    // Some legacy firmwares accept a target while stopped but
                    // apply it only after the belt begins moving. Reassert the
                    // 50-percent start point at that transition.
                    _ = try enqueueSpeedCommand(
                        tenths: plan.startTenths,
                        label: L10n.format("Anlauframpe Start bestätigen %.1f km/h", Double(plan.startTenths) / 10, table: "Bluetooth"),
                        isRampSpeed: true
                    )
                } catch {
                    cancelManualRamp(clearPendingSpeed: true)
                    connectionState = .failed(error.localizedDescription)
                    return
                }
                beginManualRamp(plan)
            } else {
                waitingManualRampPlan = nil
                activeRampTargetSpeed = nil
            }
        }

        if activeManualRampPlan != nil {
            if status.mode != .manual || definitelyStopped || remoteOverride {
                cancelManualRamp(clearPendingSpeed: true)
            }
        }
    }

    private func beginManualRamp(_ plan: WalkingPadSpeedRampPlan) {
        waitingManualRampPlan = nil
        guard plan.startTenths < plan.targetTenths else {
            activeRampTargetSpeed = nil
            return
        }

        let sessionIdentifier = UUID()
        rampSessionIdentifier = sessionIdentifier
        activeManualRampPlan = plan
        activeManualRampStartedAt = ProcessInfo.processInfo.systemUptime
        lastRampSpeedTenths = plan.startTenths
        activeRampTargetSpeed = Double(plan.targetTenths) / 10
        scheduleNextRampTick(sessionIdentifier: sessionIdentifier)
    }

    private func scheduleNextRampTick(sessionIdentifier: UUID) {
        guard rampSessionIdentifier == sessionIdentifier,
              let plan = activeManualRampPlan,
              let startedAt = activeManualRampStartedAt
        else { return }

        let elapsedMilliseconds = max(
            0,
            Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        )
        let nextBoundary = min(
            plan.durationMilliseconds,
            ((elapsedMilliseconds / 1_000) + 1) * 1_000
        )
        let delayMilliseconds = max(1, nextBoundary - elapsedMilliseconds)

        let workItem = DispatchWorkItem { [weak self] in
            self?.advanceManualRamp(sessionIdentifier: sessionIdentifier)
        }
        rampWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(delayMilliseconds),
            execute: workItem
        )
    }

    private func advanceManualRamp(sessionIdentifier: UUID) {
        let now = ProcessInfo.processInfo.systemUptime
        guard rampSessionIdentifier == sessionIdentifier,
              let plan = activeManualRampPlan,
              let startedAt = activeManualRampStartedAt,
              WalkingPadLinkPolicy.hasFreshStatus(lastStatusUptime: lastStatusUptime, now: now),
              isReady,
              !isStopPending,
              status?.mode == .manual,
              status?.isRunning == true
        else {
            cancelManualRamp(clearPendingSpeed: true)
            return
        }

        let elapsedMilliseconds = min(
            plan.durationMilliseconds,
            max(0, Int((now - startedAt) * 1_000))
        )
        let nextTenths = plan.targetTenths(
            atElapsedMilliseconds: elapsedMilliseconds
        )

        if nextTenths != lastRampSpeedTenths {
            do {
                _ = try enqueueSpeedCommand(
                    tenths: nextTenths,
                    label: L10n.format("Anlauframpe %.1f km/h", Double(nextTenths) / 10, table: "Bluetooth"),
                    isRampSpeed: true
                )
                lastRampSpeedTenths = nextTenths
            } catch {
                cancelManualRamp(clearPendingSpeed: true)
                connectionState = .failed(error.localizedDescription)
                return
            }
        }

        if elapsedMilliseconds >= plan.durationMilliseconds {
            finishManualRamp()
        } else {
            scheduleNextRampTick(sessionIdentifier: sessionIdentifier)
        }
    }

    private func finishManualRamp() {
        rampWorkItem?.cancel()
        rampWorkItem = nil
        rampSessionIdentifier = nil
        activeManualRampPlan = nil
        activeManualRampStartedAt = nil
        lastRampSpeedTenths = nil
        activeRampTargetSpeed = nil
    }

    private func cancelManualRamp(clearPendingSpeed: Bool) {
        rampWorkItem?.cancel()
        rampWorkItem = nil
        rampSessionIdentifier = nil
        activeManualRampPlan = nil
        activeManualRampStartedAt = nil
        lastRampSpeedTenths = nil
        waitingManualRampPlan = nil
        activeRampTargetSpeed = nil

        commandQueue.removeAll(where: \.isRampSpeed)
        if scheduledCommand?.isRampSpeed == true {
            scheduledWorkItem?.cancel()
            scheduledWorkItem = nil
            scheduledCommand = nil
            processNextCommand()
        }
        if clearPendingSpeed {
            clearPendingSpeedTarget()
        }
    }

    private func cancelStartAndManualRamp(clearPendingSpeed: Bool) {
        startVerificationWorkItem?.cancel()
        startVerificationWorkItem = nil
        if pendingStartContext != nil, pendingMode != nil {
            cancelPendingModeChange(resetState: true)
        }
        pendingStartContext = nil
        isStartPending = false
        hasWrittenStartCommand = false
        commandQueue.removeAll { $0.condition.isStartPreparation }
        if scheduledCommand?.condition.isStartPreparation == true {
            scheduledWorkItem?.cancel()
            scheduledWorkItem = nil
            scheduledCommand = nil
        }
        cancelManualRamp(clearPendingSpeed: clearPendingSpeed)
    }

    private func scheduleProfileVerification(for targetTenths: Int) {
        profileVerificationWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.pendingMaximumSpeedTenths == targetTenths else { return }

            if !self.didRetryProfileVerification, self.isReady {
                self.didRetryProfileVerification = true
                self.enqueue(WalkingPadCommand.profile, label: L10n.text("Geräteprofil erneut prüfen", table: "Bluetooth"))
                self.scheduleProfileVerification(for: targetTenths)
                return
            }

            let actual = self.profile?.maximumSpeedTenths
            self.pendingMaximumSpeedTenths = nil
            if let actual {
                self.maximumSpeedUpdateState = .failed(
                    L10n.format("Das WalkingPad meldet weiterhin %.1f statt %.1f km/h.", Double(actual) / 10, Double(targetTenths) / 10, table: "Bluetooth")
                )
            } else {
                self.maximumSpeedUpdateState = .failed(L10n.text("Das WalkingPad hat die Einstellung nicht bestätigt.", table: "Bluetooth"))
            }
        }
        profileVerificationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: workItem)
    }

    private func beginModeChange(_ mode: WalkingPadMode) {
        modeVerificationWorkItem?.cancel()
        cancelManualRamp(clearPendingSpeed: true)
        clearPendingSpeedTarget()
        coalesceUnwrittenSpeedCommands()
        commandQueue.removeAll(where: \.isPolling)
        pendingMode = mode
        modeUpdateState = .updating(mode)

        enqueue(WalkingPadCommand.setMode(mode), label: L10n.format("Modus %@", mode.displayName, table: "Bluetooth"),
                condition: pendingStartContext == nil ? .none : .stoppedForStart(expectedMode: nil))
        enqueue(WalkingPadCommand.status, label: L10n.text("Modus prüfen", table: "Bluetooth"), isPolling: true)
        scheduleModeVerification(for: mode)
    }

    private func scheduleModeVerification(for target: WalkingPadMode) {
        modeVerificationWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.pendingMode == target else { return }

            self.pendingMode = nil
            self.modeVerificationWorkItem = nil
            if self.pendingStartContext?.mode == target {
                self.cancelStartAndManualRamp(clearPendingSpeed: true)
            }
            let actual = self.status?.mode?.displayName ?? L10n.text("unbekannt", table: "Bluetooth")
            self.modeUpdateState = .failed(
                requested: target,
                message: L10n.format("Moduswechsel nicht bestätigt: Das WalkingPad meldet weiterhin %@.", actual, table: "Bluetooth")
            )
        }
        modeVerificationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: workItem)
    }

    private func verifyModeUpdate(with status: WalkingPadStatus) {
        guard let actualMode = status.mode else { return }
        guard let target = pendingMode else {
            switch modeUpdateState {
            case .succeeded(let confirmedMode) where confirmedMode != actualMode:
                modeUpdateState = .idle
            case .failed(let requestedMode, _) where requestedMode == actualMode:
                modeUpdateState = .succeeded(requestedMode)
            default:
                break
            }
            return
        }
        guard actualMode == target else { return }

        let startContext = pendingStartContext?.mode == target
            ? pendingStartContext
            : nil
        modeVerificationWorkItem?.cancel()
        modeVerificationWorkItem = nil
        pendingMode = nil
        modeUpdateState = .succeeded(target)

        if let startContext {
            prepareStart(using: startContext, afterModeChange: true)
        }
    }

    private func cancelPendingModeChange(resetState: Bool) {
        modeVerificationWorkItem?.cancel()
        modeVerificationWorkItem = nil
        pendingMode = nil
        if resetState {
            modeUpdateState = .idle
        }
    }

    private func verifyMaximumSpeedUpdate(with profile: WalkingPadProfile) {
        guard let target = pendingMaximumSpeedTenths else { return }
        guard profile.maximumSpeedTenths == target else { return }

        profileVerificationWorkItem?.cancel()
        profileVerificationWorkItem = nil
        pendingMaximumSpeedTenths = nil
        maximumSpeedUpdateState = .succeeded(valueTenths: target)
    }

    /// Clears all state tied to one physical BLE link. The caller decides
    /// whether the peripheral itself is released or retained for system
    /// AutoReconnect. No motion or control command is restored afterwards.
    private func resetRuntimeForLinkInterruption() {
        connectionAttemptGeneration &+= 1
        responseFrameAssembler.reset()
        pollingTimer?.invalidate()
        pollingTimer = nil
        automaticConnectionTimeoutWorkItem?.cancel()
        automaticConnectionTimeoutWorkItem = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        profileVerificationWorkItem?.cancel()
        profileVerificationWorkItem = nil
        pendingMaximumSpeedTenths = nil
        didRetryProfileVerification = false
        maximumSpeedUpdateState = .idle

        commandQueue.removeAll()
        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
        scheduledCommand = nil

        isReady = false
        statusExpiryWorkItem?.cancel()
        statusExpiryWorkItem = nil
        hasFreshStatus = false
        status = nil
        lastStatusUptime = nil
        statusPollSentUptime = nil
        statusWriteTransport = .probingWithoutResponse
        statusPollCanBeAttributed = false
        pendingNonPollingA2Responses = 0
        consecutiveStatusPollTimeouts = 0
        statusFallbackSuccessCount = 0
        needsInitialProfileRequest = false
        profile = nil
        isStopPending = false
        hasWrittenStopCommand = false
        cancelStartAndManualRamp(clearPendingSpeed: true)
        cancelPendingModeChange(resetState: true)
        lastCommandedSpeed = nil
        notifyCharacteristic = nil
        writeCharacteristic = nil
        activeServiceObjects.removeAll()
        pendingServiceDiscovery.removeAll()
        didLogExpectedWriteResponseError = false
    }

    private func disconnect(resetState: Bool) {
        let canIssueBluetoothCommands = centralManager?.state == .poweredOn
        if canIssueBluetoothCommands {
            centralManager.stopScan()
        }

        let peripheral = connectedPeripheral
        resetRuntimeForLinkInterruption()
        if let peripheral {
            peripheral.delegate = nil
            if canIssueBluetoothCommands {
                centralManager.cancelPeripheralConnection(peripheral)
            }
        }
        connectedPeripheral = nil

        if resetState {
            connectionState = .disconnected
        }
    }

    private func markReady(for peripheral: CBPeripheral) {
        guard connectedPeripheral === peripheral else { return }
        guard writeCharacteristic != nil, notifyCharacteristic?.isNotifying == true else { return }

        let becameReady = !isReady
        isReady = true
        connectionState = .ready(displayName(for: peripheral))
        automaticConnectionTimeoutWorkItem?.cancel()
        automaticConnectionTimeoutWorkItem = nil
        remember(peripheral)
        guard becameReady else { return }
        if writeCharacteristic?.properties.contains(.writeWithoutResponse) != true {
            statusWriteTransport = .withResponse
        }
        needsInitialProfileRequest = true
        startPolling()
        enqueue(WalkingPadCommand.status, label: L10n.text("Status", table: "Bluetooth"), isPolling: true)
    }

    private func startPolling() {
        pollingTimer?.invalidate()
        pollingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isReady else { return }

                if let sentAt = self.statusPollSentUptime {
                    let elapsed = ProcessInfo.processInfo.systemUptime - sentAt
                    guard elapsed >= self.statusResponseTimeout else { return }

                    self.statusPollSentUptime = nil
                    self.statusPollCanBeAttributed = false
                    self.consecutiveStatusPollTimeouts += 1
                    if self.statusWriteTransport != .withResponse,
                       self.consecutiveStatusPollTimeouts >= self.statusFailureLimit {
                        self.statusWriteTransport = .withResponse
                        self.statusFallbackSuccessCount = 0
                        self.appendLog(
                            direction: .received,
                            label: L10n.text("Statusabfrage dreimal unbeantwortet; ATT-Fallback aktiv", table: "Bluetooth"),
                            data: Data()
                        )
                    }
                }

                guard self.commandQueue.isEmpty, self.scheduledCommand == nil else { return }
                self.enqueue(WalkingPadCommand.status, label: L10n.text("Status", table: "Bluetooth"), isPolling: true)
            }
        }
    }

    private func enqueue(
        _ data: Data,
        label: String,
        isPolling: Bool = false,
        urgent: Bool = false,
        commandedSpeed: Double? = nil,
        minimumInterval: TimeInterval? = nil,
        isRampSpeed: Bool = false,
        startsBelt: Bool = false,
        stopsBelt: Bool = false,
        rampPlan: WalkingPadSpeedRampPlan? = nil,
        condition: CommandCondition = .none
    ) {
        let command = QueuedCommand(
            data: data,
            label: label,
            isPolling: isPolling,
            commandedSpeed: commandedSpeed,
            minimumInterval: minimumInterval ?? minimumCommandInterval,
            isRampSpeed: isRampSpeed,
            startsBelt: startsBelt,
            stopsBelt: stopsBelt,
            rampPlan: rampPlan,
            condition: condition
        )
        if urgent {
            commandQueue.removeAll(where: \.isPolling)
            commandQueue.insert(command, at: 0)
        } else {
            commandQueue.append(command)
        }
        processNextCommand()
    }

    @discardableResult
    private func enqueueSpeedCommand(
        tenths: Int,
        label: String,
        isRampSpeed: Bool,
        beforeStart: Bool = false
    ) throws -> Bool {
        let speed = Double(tenths) / 10
        let packet = try WalkingPadCommand.setSpeed(kilometersPerHour: speed)
        coalesceUnwrittenSpeedCommands()
        setPendingSpeedTarget(tenths: tenths)
        enqueue(
            packet,
            label: label,
            commandedSpeed: speed,
            isRampSpeed: isRampSpeed,
            condition: beforeStart ? .stoppedForStart(expectedMode: .manual) : .runningManually
        )
        return true
    }

    @discardableResult
    private func coalesceUnwrittenSpeedCommands(includingRamp: Bool = true) -> Bool {
        let matches: (QueuedCommand) -> Bool = { $0.commandedSpeed != nil && (includingRamp || !$0.isRampSpeed) }
        commandQueue.removeAll(where: matches)
        guard let scheduledCommand, matches(scheduledCommand) else { return false }

        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
        self.scheduledCommand = nil
        return true
    }

    private func setPendingSpeedTarget(tenths: Int) {
        speedTargetState.setPendingTarget(tenths: tenths, actualSpeed: status?.speedKilometersPerHour)
        pendingSpeedTarget = speedTargetState.pendingTarget
    }

    private func clearPendingSpeedTarget() {
        if speedTargetState.clear() || pendingSpeedTarget != nil {
            pendingSpeedTarget = nil
        }
    }

    private func reconcilePendingSpeedTarget(with status: WalkingPadStatus, remoteOverride: Bool) {
        if status.mode != .manual || remoteOverride {
            clearPendingSpeedTarget()
            if remoteOverride, isStartPending, !hasWrittenStartCommand {
                cancelStartAndManualRamp(clearPendingSpeed: true)
            }
            coalesceUnwrittenSpeedCommands()
            processNextCommand()
            return
        }
        if speedTargetState.reconcile(
            actualSpeed: status.speedKilometersPerHour,
            isManual: true
        ) {
            pendingSpeedTarget = nil
            // A speed request that was superseded while awaiting BLE capacity
            // must not be sent later on a stale assumption. Preserve the
            // explicit pre-start/ramp sequence, which owns its own cancellation.
            if coalesceUnwrittenSpeedCommands(includingRamp: false) {
                processNextCommand()
            }
        }
    }

    private func processNextCommand() {
        guard scheduledCommand == nil, !commandQueue.isEmpty else { return }

        let command = commandQueue.removeFirst()
        let elapsed = ProcessInfo.processInfo.systemUptime - lastCommandUptime
        let delay = max(0, command.minimumInterval - elapsed)
        scheduledCommand = command

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduledWorkItem = nil
            if self.write(command) {
                self.scheduledCommand = nil
                self.processNextCommand()
            }
        }
        scheduledWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    /// Returns `true` once CoreBluetooth accepted the write for dispatch. A
    /// `false` result keeps `scheduledCommand` in place until CoreBluetooth
    /// signals that write-without-response capacity is available again.
    @discardableResult
    private func write(_ command: QueuedCommand) -> Bool {
        guard
            isReady,
            let peripheral = connectedPeripheral,
            let characteristic = writeCharacteristic
        else { return true }

        // A queued command (including one waiting for BLE capacity) may be
        // written later than the click that authorized it. STOP never needs A2.
        switch command.condition {
        case .stoppedForStart(let expectedMode):
            guard isBeltDefinitelyStopped, expectedMode == nil || status?.mode == expectedMode else {
                scheduledCommand = nil
                cancelStartAndManualRamp(clearPendingSpeed: true)
                return true
            }
        case .stoppedForProfile where !isBeltDefinitelyStopped:
            profileVerificationWorkItem?.cancel()
            profileVerificationWorkItem = nil
            pendingMaximumSpeedTenths = nil
            maximumSpeedUpdateState = .failed(L10n.text("Das Band muss zum Speichern vollständig stillstehen.", table: "Bluetooth"))
            return true
        case .runningManually where !statusIsCurrent || status?.mode != .manual || status?.isRunning != true:
            scheduledCommand = nil
            cancelManualRamp(clearPendingSpeed: true)
            return true
        default:
            break
        }

        // FE02 advertises both write modes, but this SF-2310 rejects nearly
        // every ATT Write Response with vendor error 0x80 while still sending
        // the requested A2 status. Probe harmless status requests without an
        // ATT response and use the A2 frame as their semantic acknowledgement.
        // Motion/control commands keep the previously verified write mode.
        let supportsWriteWithoutResponse = characteristic.properties.contains(.writeWithoutResponse)
        let useWriteWithoutResponseForStatus = command.isPolling
            && supportsWriteWithoutResponse
            && statusWriteTransport != .withResponse
        let writeType: CBCharacteristicWriteType
        if useWriteWithoutResponseForStatus {
            writeType = .withoutResponse
        } else if characteristic.properties.contains(.write) {
            writeType = .withResponse
        } else {
            writeType = .withoutResponse
        }
        if writeType == .withoutResponse,
           !peripheral.canSendWriteWithoutResponse {
            return false
        }

        let now = ProcessInfo.processInfo.systemUptime
        lastCommandUptime = now
        peripheral.writeValue(command.data, for: characteristic, type: writeType)
        if command.isPolling {
            statusPollSentUptime = now
            statusPollCanBeAttributed = pendingNonPollingA2Responses == 0
        } else if command.data.dropFirst().first == 0xA2 {
            // An A2 response following a control command cannot safely prove
            // that the preceding status probe was understood.
            statusPollCanBeAttributed = false
            pendingNonPollingA2Responses += 1
        }
        if let commandedSpeed = command.commandedSpeed {
            lastCommandedSpeed = commandedSpeed
        }
        if command.startsBelt {
            hasWrittenStartCommand = true
            waitingManualRampPlan = command.rampPlan
            scheduleStartVerification()
        }
        if command.stopsBelt {
            hasWrittenStopCommand = true
        }
        appendLog(direction: .sent, label: command.label, data: command.data)
        if !command.isPolling {
            controlCommandLog.insert(
                PacketLogEntry(direction: .sent, label: command.label, hex: command.data.walkingPadHex),
                at: 0
            )
            if controlCommandLog.count > 20 {
                controlCommandLog.removeLast(controlCommandLog.count - 20)
            }
        }
        return true
    }

    private func appendLog(direction: PacketLogEntry.Direction, label: String, data: Data) {
        packetLog.insert(
            PacketLogEntry(direction: direction, label: label, hex: data.walkingPadHex),
            at: 0
        )
        if packetLog.count > 60 {
            packetLog.removeLast(packetLog.count - 60)
        }
    }

    private func displayName(for peripheral: CBPeripheral) -> String {
        peripheral.name ?? "WalkingPad"
    }

    private func updateBluetoothState(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            if !isReady { connectionState = .idle }
        case .poweredOff:
            connectionState = .bluetoothUnavailable(L10n.text("Bitte Bluetooth in den Systemeinstellungen einschalten.", table: "Bluetooth"))
        case .unauthorized:
            connectionState = .bluetoothUnavailable(L10n.text("Bluetooth-Zugriff wurde nicht erlaubt. Bitte in Datenschutz & Sicherheit → Bluetooth freigeben.", table: "Bluetooth"))
        case .unsupported:
            connectionState = .bluetoothUnavailable(L10n.text("Dieser Mac unterstützt Bluetooth Low Energy nicht.", table: "Bluetooth"))
        case .resetting:
            connectionState = .bluetoothUnavailable(L10n.text("Bluetooth wird gerade neu gestartet.", table: "Bluetooth"))
        case .unknown:
            connectionState = .bluetoothUnavailable(L10n.text("Bluetooth-Status wird ermittelt.", table: "Bluetooth"))
        @unknown default:
            connectionState = .bluetoothUnavailable(L10n.text("Unbekannter Bluetooth-Status.", table: "Bluetooth"))
        }
    }

    private func formattedSpeed(_ speed: Double?) -> String {
        guard let speed else { return "–" }
        return L10n.format("%.1f km/h", speed, table: "Bluetooth")
    }

    private var modeUpdateDescription: String {
        switch modeUpdateState {
        case .idle:
            "–"
        case .updating(let mode):
            L10n.format("%@ angefordert – Bestätigung ausstehend", mode.displayName, table: "Bluetooth")
        case .succeeded(let mode):
            L10n.format("%@ vom Pad bestätigt", mode.displayName, table: "Bluetooth")
        case .failed(_, let message):
            message
        }
    }

    private func formattedSensitivity(_ value: UInt8?) -> String {
        switch value {
        case 1: L10n.text("Hoch (1)", table: "Bluetooth")
        case 2: L10n.text("Mittel (2)", table: "Bluetooth")
        case 3: L10n.text("Niedrig (3)", table: "Bluetooth")
        case .some(let value): L10n.format("Unbekannt (%d)", Int(value), table: "Bluetooth")
        case nil: "–"
        }
    }

    private var manualRampStateDescription: String {
        if isStopPending { return L10n.text("STOPP ausstehend", table: "Bluetooth") }
        if isStartPending { return L10n.text("Start wird vorbereitet", table: "Bluetooth") }
        if let activeRampTargetSpeed {
            return L10n.format("aktiv bis %.1f km/h", activeRampTargetSpeed, table: "Bluetooth")
        }
        return L10n.text("aus", table: "Bluetooth")
    }

}

extension WalkingPadBluetoothManager: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            updateBluetoothState(central.state)
            attemptRememberedConnectionIfNeeded()
        } else {
            didAttemptRememberedConnectionThisPowerCycle = false
            disconnect(resetState: false)
            updateBluetoothState(central.state)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = advertisedName ?? peripheral.name ?? L10n.text("Unbenanntes BLE-Gerät", table: "Bluetooth")
        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let lowercasedName = name.lowercased()
        let isCandidate = advertisedServices.contains(where: controlServiceUUIDs.contains)
            || ["walking", "kingsmith", "king smith", "ks-", "skandika"].contains(where: lowercasedName.contains)

        guard isCandidate else { return }

        let device = DiscoveredDevice(
            peripheral: peripheral,
            name: name,
            rssi: RSSI.intValue,
            isLikelyWalkingPad: isCandidate
        )

        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }

        devices.sort { $0.rssi > $1.rssi }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard connectedPeripheral === peripheral else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        // A slow radio connection can consume the complete link deadline. Once
        // CoreBluetooth reports a successful link, that deadline must no longer
        // be allowed to cancel the connection while GATT is being discovered.
        automaticConnectionTimeoutWorkItem?.cancel()
        automaticConnectionTimeoutWorkItem = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        responseFrameAssembler.reset()
        didLogExpectedWriteResponseError = false
        peripheral.delegate = self
        connectionState = .discovering(displayName(for: peripheral))
        gattProfile.append(L10n.text("Verbunden – vollständige GATT-Erkennung gestartet", table: "Bluetooth"))
        peripheral.discoverServices(nil)
        let name = displayName(for: peripheral)
        scheduleConnectionTimeout(
            for: peripheral,
            after: gattReadinessTimeout,
            failureMessage: L10n.format("Die Verbindung mit %@ steht, aber die BLE-Einrichtung wurde nicht abgeschlossen. Bitte erneut verbinden.", name, table: "Bluetooth")
        )
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard connectedPeripheral === peripheral else { return }
        resetRuntimeForLinkInterruption()
        peripheral.delegate = nil
        connectedPeripheral = nil
        connectionState = .failed(error?.localizedDescription ?? L10n.text("Das Gerät hat die Verbindung abgelehnt.", table: "Bluetooth"))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard connectedPeripheral === peripheral else { return }
        reconnectAfterUnexpectedDisconnect(peripheral, error: error)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        timestamp: CFAbsoluteTime,
        isReconnecting: Bool,
        error: Error?
    ) {
        guard connectedPeripheral === peripheral else { return }
        guard isReconnecting else {
            reconnectAfterUnexpectedDisconnect(peripheral, error: error)
            return
        }

        let name = displayName(for: peripheral)
        resetRuntimeForLinkInterruption()
        connectionAttemptGeneration &+= 1
        peripheral.delegate = self
        connectionState = .connecting(name)
        gattProfile.append(L10n.text("Verbindung unterbrochen – macOS verbindet automatisch erneut", table: "Bluetooth"))
        scheduleConnectionTimeout(
            for: peripheral,
            after: linkConnectionTimeout,
            failureMessage: L10n.format("Das Gerät %@ ist nicht erreichbar. Bitte einschalten und erneut verbinden.", name, table: "Bluetooth")
        )
    }
}

extension WalkingPadBluetoothManager: @preconcurrency CBPeripheralDelegate {
    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard connectedPeripheral === peripheral,
              characteristic === writeCharacteristic,
              let error
        else { return }

        if characteristic.properties.contains(.write),
           characteristic.properties.contains(.writeWithoutResponse) {
            guard !didLogExpectedWriteResponseError else { return }
            didLogExpectedWriteResponseError = true
            appendLog(
                direction: .received,
                label: L10n.text("FE02-ATT-Quittung ignoriert; Gerätestatus ist maßgeblich", table: "Bluetooth"),
                data: Data()
            )
            return
        }

        appendLog(
            direction: .received,
            label: L10n.format("FE02-Schreibfehler: %@", error.localizedDescription, table: "Bluetooth"),
            data: Data()
        )
        // didWriteValueFor identifies only the characteristic, not the command.
        // It must therefore never cancel a pending START, STOPP or ramp based on
        // global state. Application-level A2/A6 responses and their existing
        // verification timeouts remain authoritative.
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard connectedPeripheral === peripheral,
              scheduledWorkItem == nil,
              let command = scheduledCommand
        else { return }

        if write(command) {
            scheduledCommand = nil
            processNextCommand()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard connectedPeripheral === peripheral else { return }
        if let error {
            failCurrentConnection(
                L10n.format("Services konnten nicht gelesen werden: %@", error.localizedDescription, table: "Bluetooth"),
                for: peripheral
            )
            return
        }

        let services = peripheral.services ?? []
        guard !services.isEmpty else {
            failCurrentConnection(L10n.text("Das Gerät meldet keine BLE-Services.", table: "Bluetooth"), for: peripheral)
            return
        }

        activeServiceObjects = Set(services.map(ObjectIdentifier.init))
        gattProfile.append(L10n.format("Services (%d):", services.count, table: "Bluetooth"))
        for service in services {
            gattProfile.append("  • \(service.uuid.uuidString)")
            pendingServiceDiscovery.insert(service.uuid)
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard connectedPeripheral === peripheral else { return }
        guard activeServiceObjects.contains(ObjectIdentifier(service)) else { return }
        if let error {
            failCurrentConnection(
                L10n.format("BLE-Eigenschaften konnten nicht gelesen werden: %@", error.localizedDescription, table: "Bluetooth"),
                for: peripheral
            )
            return
        }

        let characteristics = service.characteristics ?? []
        gattProfile.append(L10n.format("Service %@ – Characteristics (%d):", service.uuid.uuidString, characteristics.count, table: "Bluetooth"))

        for characteristic in characteristics {
            gattProfile.append(
                "  • \(characteristic.uuid.uuidString) [\(propertyDescription(characteristic.properties))]"
            )

            if controlServiceUUIDs.contains(service.uuid) {
                switch characteristic.uuid {
                case notifyUUID:
                    notifyCharacteristic = characteristic
                case writeUUID:
                    writeCharacteristic = characteristic
                default:
                    break
                }
            }

            if service.uuid == CBUUID(string: "180A"), characteristic.properties.contains(.read) {
                peripheral.readValue(for: characteristic)
            }
        }

        pendingServiceDiscovery.remove(service.uuid)
        if pendingServiceDiscovery.isEmpty {
            finishServiceDiscovery(for: peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard connectedPeripheral === peripheral else { return }
        guard characteristic === notifyCharacteristic else { return }
        if let error {
            failCurrentConnection(
                L10n.format("Statusmeldungen konnten nicht aktiviert werden: %@", error.localizedDescription, table: "Bluetooth"),
                for: peripheral
            )
            return
        }
        markReady(for: peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard connectedPeripheral === peripheral else { return }
        let isNotifyCharacteristic = characteristic === notifyCharacteristic
        if let error {
            if isNotifyCharacteristic {
                responseFrameAssembler.reset()
                appendLog(
                    direction: .received,
                    label: L10n.format("FE01-Fehler: %@", error.localizedDescription, table: "Bluetooth"),
                    data: Data()
                )
            }
            return
        }
        guard let data = characteristic.value else {
            if isNotifyCharacteristic {
                appendLog(direction: .received, label: L10n.text("Leere FE01-Antwort (kein Wert)", table: "Bluetooth"), data: Data())
            }
            return
        }

        guard isNotifyCharacteristic else {
            appendLog(
                direction: .received,
                label: L10n.format("Read %@", characteristic.uuid.uuidString, table: "Bluetooth"),
                data: data
            )
            if let value = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines)),
               !value.isEmpty {
                gattProfile.append("  ↳ \(characteristic.uuid.uuidString) = \(value)")
            }
            return
        }

        let hadBufferedBytes = responseFrameAssembler.bufferedByteCount > 0
        let frames = responseFrameAssembler.append(data)

        guard !frames.isEmpty else {
            let label: String
            if data.isEmpty {
                label = L10n.text("Leere FE01-Antwort", table: "Bluetooth")
            } else if responseFrameAssembler.bufferedByteCount > 0 {
                label = L10n.text("Antwortfragment", table: "Bluetooth")
            } else {
                label = L10n.text("FE01-Rohdaten (kein vollständiger A2/A6-Frame)", table: "Bluetooth")
            }
            appendLog(direction: .received, label: label, data: data)
            return
        }

        for frame in frames {
            let wasDeliveredAsCompleteFrame = !hadBufferedBytes
                && frames.count == 1
                && frame == data
            processResponseFrame(
                frame,
                label: wasDeliveredAsCompleteFrame ? L10n.text("Antwort", table: "Bluetooth") : L10n.text("Antwort (zusammengesetzt)", table: "Bluetooth"),
                peripheral: peripheral
            )
        }
    }

    private func processResponseFrame(_ data: Data, label: String, peripheral: CBPeripheral) {
        var logLabel = label
        do {
            switch data.dropFirst().first {
            case 0xA2:
                let receivedStatus = try WalkingPadStatus.parse(data)
                receivedFreshStatus(at: ProcessInfo.processInfo.systemUptime)
                let responseBelongsToControl = pendingNonPollingA2Responses > 0
                if responseBelongsToControl {
                    pendingNonPollingA2Responses -= 1
                }
                if statusPollSentUptime != nil {
                    let isAttributedStatusResponse = statusPollCanBeAttributed
                        && !responseBelongsToControl
                    statusPollSentUptime = nil
                    statusPollCanBeAttributed = false
                    if isAttributedStatusResponse {
                        consecutiveStatusPollTimeouts = 0
                        switch statusWriteTransport {
                        case .probingWithoutResponse:
                            statusWriteTransport = .withoutResponse
                            statusFallbackSuccessCount = 0
                        case .withoutResponse:
                            break
                        case .withResponse:
                            statusFallbackSuccessCount += 1
                            if statusFallbackSuccessCount >= statusFallbackSuccessesBeforeReprobe {
                                statusWriteTransport = .probingWithoutResponse
                                statusFallbackSuccessCount = 0
                            }
                        }
                    }
                }
                // This field is the last button, not an event sequence number.
                // A repeated snapshot must not override a newer local command.
                let remoteOverride = (2...4).contains(receivedStatus.remoteButton)
                    && receivedStatus.remoteButton != status?.remoteButton
                status = receivedStatus
                reconcilePendingSpeedTarget(with: receivedStatus, remoteOverride: remoteOverride)
                verifyModeUpdate(with: receivedStatus)
                updateBeltControlState(with: receivedStatus, remoteOverride: remoteOverride)
                dailyDistanceStore.record(
                    status: receivedStatus,
                    deviceIdentifier: peripheral.identifier
                )
                if needsInitialProfileRequest {
                    needsInitialProfileRequest = false
                    enqueue(WalkingPadCommand.profile, label: L10n.text("Geräteprofil", table: "Bluetooth"))
                }
            case 0xA6:
                let receivedProfile = try WalkingPadProfile.parse(data)
                profile = receivedProfile
                _ = setManualTargetSpeed(manualTargetSpeed)
                verifyMaximumSpeedUpdate(with: receivedProfile)
            default:
                // Unbekannte Antworten bleiben im Diagnoselog sichtbar.
                break
            }
        } catch {
            logLabel += L10n.format(" · Parser: %@", error.localizedDescription, table: "Bluetooth")
        }
        appendLog(direction: .received, label: logLabel, data: data)
    }

    private func finishServiceDiscovery(for peripheral: CBPeripheral) {
        guard connectedPeripheral === peripheral else { return }
        guard let notifyCharacteristic, let writeCharacteristic else {
            let hasFTMS = peripheral.services?.contains(where: { $0.uuid == CBUUID(string: "1826") }) == true
            let hint = hasFTMS
                ? L10n.text(" Das Gerät meldet stattdessen den standardisierten Fitness-Machine-Service 1826.", table: "Bluetooth")
                : ""
            failCurrentConnection(
                L10n.format("Kein unterstützter KingSmith-Kanal (FE00 oder FEE7 mit FE01/FE02) wurde gefunden.%@ Bitte den Diagnosebericht kopieren.", hint, table: "Bluetooth"),
                for: peripheral
            )
            return
        }

        guard notifyCharacteristic.properties.contains(.notify) || notifyCharacteristic.properties.contains(.indicate) else {
            failCurrentConnection(
                L10n.text("FE01 unterstützt keine Statusmeldungen. Bitte den Diagnosebericht kopieren.", table: "Bluetooth"),
                for: peripheral
            )
            return
        }
        guard writeCharacteristic.properties.contains(.write) || writeCharacteristic.properties.contains(.writeWithoutResponse) else {
            failCurrentConnection(
                L10n.text("FE02 unterstützt keine Schreibbefehle. Bitte den Diagnosebericht kopieren.", table: "Bluetooth"),
                for: peripheral
            )
            return
        }

        peripheral.setNotifyValue(true, for: notifyCharacteristic)
    }

    private func propertyDescription(_ properties: CBCharacteristicProperties) -> String {
        var names: [String] = []
        if properties.contains(.read) { names.append("read") }
        if properties.contains(.write) { names.append("write") }
        if properties.contains(.writeWithoutResponse) { names.append("writeWithoutResponse") }
        if properties.contains(.notify) { names.append("notify") }
        if properties.contains(.indicate) { names.append("indicate") }
        if properties.contains(.broadcast) { names.append("broadcast") }
        if properties.contains(.authenticatedSignedWrites) { names.append("signedWrite") }
        return names.isEmpty ? L10n.text("keine", table: "Bluetooth") : names.joined(separator: ", ")
    }
}

private struct QueuedCommand {
    let data: Data
    let label: String
    let isPolling: Bool
    let commandedSpeed: Double?
    let minimumInterval: TimeInterval
    let isRampSpeed: Bool
    let startsBelt: Bool
    let stopsBelt: Bool
    let rampPlan: WalkingPadSpeedRampPlan?
    let condition: CommandCondition
}

private enum CommandCondition {
    // The initial mode-setting write needs stillness, but START and its
    // pre-start speed also require the mode the pad actually confirmed.
    case none, stoppedForStart(expectedMode: WalkingPadMode?), stoppedForProfile, runningManually

    var isStartPreparation: Bool {
        if case .stoppedForStart = self { return true }
        return false
    }
}

private struct PendingStartContext {
    let mode: WalkingPadMode
    let rampPlan: WalkingPadSpeedRampPlan?
}

private enum StatusWriteTransport: Equatable {
    case probingWithoutResponse
    case withoutResponse
    case withResponse

    var description: String {
        switch self {
        case .probingWithoutResponse:
            L10n.text("ohne ATT-Quittung wird geprüft", table: "Bluetooth")
        case .withoutResponse:
            L10n.text("ohne ATT-Quittung, durch A2 bestätigt", table: "Bluetooth")
        case .withResponse:
            L10n.text("mit ATT-Quittung (Fallback)", table: "Bluetooth")
        }
    }
}
