import CoreBluetooth
import Foundation
import SwiftUI
import UIKit

struct Member: Identifiable, Equatable {
    let id: Int
    var name: String
}

struct FoundGroup: Identifiable {
    var id: UUID          // peripheral identifier (updates on re-sighting)
    var name: String      // host display name
    var code: String = "" // 4-digit session code (v1.3), "" for old hosts
    var rssi: Int = -127
    var lastSeen = Date()
    var peripheral: CBPeripheral
}

enum GroupMode: Equatable {
    case idle
    case scanning
    case hosting
    case joining
    case client
}

/// Talk mode (v1.6): Call = mic open, voice activity (VAD) asks for
/// the floor automatically; Push to Talk = hold the button (or latch).
/// Both use the same host-arbitrated floor: one speaker at a time.
enum TalkMode: Equatable {
    case call
    case ptt

    var label: String {
        switch self {
        case .call: return "Call"
        case .ptt: return "Push to Talk"
        }
    }
}

/// All app state + BLE host/client logic. Mirrors the Android app:
/// host advertises + GATT server + floor arbitration + audio relay;
/// clients scan, connect, HELLO, request the floor to talk.
final class IntercomViewModel: NSObject, ObservableObject {
    // MARK: Published UI state
    @Published var name: String {
        didSet { UserDefaults.standard.set(name, forKey: "memberName") }
    }
    @Published private(set) var mode: GroupMode = .idle
    @Published private(set) var members: [Member] = []
    @Published private(set) var speakerId: Int = IntercomProtocol.noSpeaker
    @Published private(set) var myId: Int = -1
    @Published private(set) var foundGroups: [FoundGroup] = []
    @Published private(set) var devicesSeen: Int = 0
    @Published private(set) var statusHeadline: String = "Ready"
    @Published private(set) var statusEvents: [String] = []
    @Published private(set) var checkLines: [String] = []
    @Published private(set) var routeKind: AudioRouteKind = .phone
    @Published private(set) var routeModeLabel: String = "Auto"
    @Published private(set) var bluetoothStateText: String = "Unknown"
    @Published private(set) var iAmSpeaking = false
    @Published private(set) var pttHeld = false
    // v1.3 session identity + proof-of-life counters
    @Published private(set) var groupCode: String = ""
    @Published private(set) var txPackets = 0
    @Published private(set) var rxPackets = 0
    @Published private(set) var txDropped = 0
    // v1.5 audio diagnosis: shown in telemetry + STATUS so a screenshot
    // proves where voice is being lost.
    @Published private(set) var rxMissing = 0
    @Published private(set) var mtuValue = 23
    // v1.4 UI: hands-free latch, mic mute, TX start (for the UI timer)
    @Published private(set) var latchLocked = false
    @Published private(set) var micMuted = false
    @Published private(set) var txStartedAt: Date? = nil
    // v1.6 Call Mode + honest status-card values
    @Published private(set) var talkMode: TalkMode = .call
    @Published private(set) var waitHint: String? = nil
    @Published private(set) var micLevel: Double = 0
    @Published private(set) var connectedSince: Date? = nil
    @Published private(set) var lastRSSI: Int? = nil

    /// Real signal wording for the status card. Clients get RSSI from
    /// the host link; a host has no RSSI API for its centrals, so it
    /// honestly shows Waiting/Connected instead of a made-up strength.
    var signalLabel: String {
        switch mode {
        case .hosting:
            return members.count > 1 ? "Connected" : "Waiting"
        case .client:
            guard let rssi = lastRSSI else { return "Connected" }
            if rssi >= -60 { return "Strong" }
            if rssi >= -75 { return "Good" }
            return "Weak"
        case .scanning:
            return "Scanning"
        case .joining:
            return "Connecting"
        case .idle:
            return bluetoothStateText == "ON" ? "BT on"
                : bluetoothStateText == "OFF" ? "BT off" : "Bluetooth"
        }
    }

    var inGroup: Bool { mode == .hosting || mode == .client }
    var someoneElseTalking: Bool {
        speakerId != IntercomProtocol.noSpeaker && speakerId != myId
    }

    // MARK: BLE
    private let serviceUUID = CBUUID(string: IntercomProtocol.serviceUUIDString)
    private let audioUUID = CBUUID(string: IntercomProtocol.audioUUIDString)
    private let controlUUID = CBUUID(string: IntercomProtocol.controlUUIDString)

    private var centralManager: CBCentralManager!
    private var peripheralManager: CBPeripheralManager!

    // Client side
    private var hostPeripheral: CBPeripheral?
    private var audioCharacteristic: CBCharacteristic?
    private var controlCharacteristic: CBCharacteristic?
    private var welcomed = false
    private var helloTimer: Timer?
    private var joinDeadline: DispatchWorkItem?
    private var scanDeadline: DispatchWorkItem?
    private var seenDeviceIds: Set<UUID> = []
    private var floorRequested = false
    private var audioSubscribed = false
    private var controlSubscribed = false
    private var helloStarted = false
    private var lastHostMessageAt: Date?
    private var heartbeatTimer: Timer?
    private var floorRetryTimer: Timer?
    // v1.6 Call Mode VAD state (main queue only, like the rest)
    private var callCaptureActive = false
    private var callWantFloor = false
    private var preRoll: [[Int16]] = []
    private var voiceRun = 0
    private var lastVoiceAt = Date.distantPast
    private var lastRemoteEndAt = Date.distantPast
    private var noiseFloor: Double = 250
    private var rxLoggedOnce = false
    private var txDropLoggedOnce = false
    private var peerVersionWarned = false
    private var lastRxFrameSamples = IntercomProtocol.frameSamples
    private var actionInFlight = false

    // Host side
    private var mutableAudioChar: CBMutableCharacteristic?
    private var mutableControlChar: CBMutableCharacteristic?
    private struct HostClient {
        var central: CBCentral
        var id: Int = -1
        var name: String = ""
        var subscribedAudio = false
        var subscribedControl = false
        var appVersion = ""
        var versionWarned = false
        var lastSeen = Date()
    }
    private var hostClients: [UUID: HostClient] = [:]
    private var pendingControlNotifies: [(Data, [CBCentral]?)] = []
    private var burstDeadline: DispatchWorkItem?
    private var serviceAdded = false
    private var wantAdvertise = false
    private var hostGeneration = 0

    // MARK: Audio
    let audio = AudioIO()
    private var encoder = Adpcm()
    private var decoder = Adpcm()
    private var txSeq = 0
    private var firstPacketOfBurst = true
    private var lastRxSeq: [Int: Int] = [:]

    private var cachedName: String {
        IntercomProtocol.sanitizeName(name)
    }

    override init() {
        self.name = UserDefaults.standard.string(forKey: "memberName") ?? ""
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
        peripheralManager = CBPeripheralManager(delegate: self, queue: nil)

        audio.onLog = { [weak self] msg in self?.log(msg) }
        audio.onRouteChanged = { [weak self] route in
            guard let self = self else { return }
            self.routeKind = route
            self.routeModeLabel = self.audio.routeMode.label
        }
        audio.onMicChunk = { [weak self] samples in
            // Encode + send on the main queue (BLE managers live there).
            DispatchQueue.main.async { self?.handleMicChunk(samples) }
        }
        routeKind = audio.currentRoute

        log("One phone taps Create Group. The others tap Join Group.")
        #if DEBUG
        log(ProtocolSelfTest.run())
        #endif
    }

    // MARK: - Status log

    func log(_ message: String) {
        if Thread.isMainThread {
            appendLog(message)
        } else {
            DispatchQueue.main.async { [weak self] in self?.appendLog(message) }
        }
    }

    private func appendLog(_ message: String) {
        statusHeadline = message
        statusEvents.append(message)
        if statusEvents.count > 9 {
            statusEvents.removeFirst(statusEvents.count - 9)
        }
    }

    /// One STATUS line with the audio numbers, at burst end.
    private func logAudioStats(_ why: String) {
        log("Audio \(why): MTU \(mtuValue), TX \(txPackets) "
            + "(dropped \(txDropped)), RX \(rxPackets) "
            + "(missing \(rxMissing)), buffer underruns "
            + "\(audio.underrunCount), jitter buffer "
            + "\(audio.jitterTargetMs) ms.")
    }

    private func warnPeerVersion(_ peerVersion: String, _ peerName: String) {
        guard peerVersion != IntercomProtocol.appVersion else { return }
        log("WARNING: \(peerName) is running version "
            + (peerVersion.isEmpty ? "1.4 or older" : peerVersion)
            + " — voice will NOT work properly between versions. "
            + "Install Version \(IntercomProtocol.appVersion) on BOTH phones.")
    }

    // MARK: - Run Check

    func runCheck() {
        var lines: [String] = []
        let btState = centralManager.state
        lines.append(btState == .poweredOn
            ? "✓ Bluetooth is ON"
            : "✗ Bluetooth: \(stateText(btState)) — turn Bluetooth on")
        lines.append(audio.micPermissionGranted
            ? "✓ Microphone permission granted"
            : "✗ Microphone permission not granted yet (asked when you create/join)")
        lines.append("✓ This iPhone can host a group (BLE advertising)")
        lines.append(audio.earbudsDetected
            ? "✓ Bluetooth earbuds/headset: detected"
            : "• Bluetooth earbuds/headset: not detected (phone mic + speaker will be used)")
        lines.append("• Talk mode: \(talkMode.label)"
            + (talkMode == .call
               ? " (mic opens in a group, just talk)"
               : " (hold the button to talk)"))
        lines.append("• Audio route now: \(audio.detectRoute().label) (\(audio.routeMode.label))")
        lines.append(audio.outputVolumePercent > 0
            ? "✓ Volume \(audio.outputVolumePercent)%"
            : "✗ Volume is 0% — turn it up")
        lines.append("• \(UIDevice.current.name), iOS \(UIDevice.current.systemVersion), app Version \(IntercomProtocol.appVersion)")
        checkLines = lines
        log("Check complete. Any ✗ line is the problem to fix first.")
        if !audio.micPermissionGranted {
            audio.requestMicPermission { [weak self] granted in
                self?.log(granted
                    ? "Microphone permission granted ✓"
                    : "ERROR: Microphone permission denied. Enable it in Settings > Group Intercom.")
            }
        }
    }

    func cycleAudioRoute() {
        audio.activateSession()
        audio.cycleRouteMode()
        routeKind = audio.currentRoute
        routeModeLabel = audio.routeMode.label
        log("Audio mode: \(audio.routeMode.label) — now using \(audio.detectRoute().label)")
    }

    // MARK: - Create group (host)

    func createGroup() {
        guard mode == .idle || mode == .scanning, !actionInFlight else { return }
        actionInFlight = true
        stopScan()
        guard peripheralManager.state == .poweredOn else {
            actionInFlight = false
            log("ERROR: Bluetooth is \(stateText(peripheralManager.state)). Turn Bluetooth on, then tap Create Group again.")
            return
        }
        audio.requestMicPermission { [weak self] granted in
            guard let self = self else { return }
            self.actionInFlight = false
            guard self.mode == .idle || self.mode == .scanning else { return }
            if !granted {
                self.log("ERROR: Microphone permission denied. Enable it in Settings > Group Intercom.")
            }
            self.startHosting()
        }
    }

    private func startHosting() {
        hostGeneration += 1
        mode = .hosting
        myId = IntercomProtocol.hostId
        speakerId = IntercomProtocol.noSpeaker
        groupCode = String(format: "%04d", Int.random(in: 1000...9999))
        txPackets = 0; rxPackets = 0; txDropped = 0; rxMissing = 0
        peerVersionWarned = false
        audio.resetAudioStats()
        rxLoggedOnce = false; txDropLoggedOnce = false
        lastRxSeq = [:]
        foundGroups = []
        members = [Member(id: 0, name: cachedName)]
        hostClients = [:]
        pendingControlNotifies = []
        connectedSince = Date()
        lastRSSI = nil
        audio.activateSession()
        startCallCapture()
        updatePacketSize()
        startHeartbeat()

        if serviceAdded && (mutableAudioChar == nil || mutableControlChar == nil) {
            // Stale flag from a previous session (v1.2 could advertise a
            // service that no longer exists). Rebuild from scratch.
            peripheralManager.removeAllServices()
            serviceAdded = false
        }
        if !serviceAdded {
            let audioChar = CBMutableCharacteristic(
                type: audioUUID,
                properties: [.writeWithoutResponse, .notify],
                value: nil,
                permissions: [.writeable])
            let controlChar = CBMutableCharacteristic(
                type: controlUUID,
                properties: [.write, .notify],
                value: nil,
                permissions: [.writeable])
            mutableAudioChar = audioChar
            mutableControlChar = controlChar
            let service = CBMutableService(type: serviceUUID, primary: true)
            service.characteristics = [audioChar, controlChar]
            wantAdvertise = true
            peripheralManager.add(service)
            log("Creating group… Code \(groupCode) — the other phones must join THIS code.")
        } else {
            startAdvertising()
        }
    }

    private func startAdvertising() {
        // iOS allows only local name + service UUIDs in advertising.
        // Android's scanner falls back to the device/local name, and the
        // real host name also arrives in WELCOME/ROSTER.
        // "Name #1234": joiners see the session code on the button and
        // cannot silently join a stale old group.
        let shortName = String(cachedName.prefix(10))
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [serviceUUID],
            CBAdvertisementDataLocalNameKey: "\(shortName) #\(groupCode)"
        ])
    }

    // MARK: - Join group (client)

    func joinGroupTapped() {
        guard mode == .idle, !actionInFlight else { return }
        guard centralManager.state == .poweredOn else {
            log("ERROR: Bluetooth is \(stateText(centralManager.state)). Turn Bluetooth on, then tap Join Group again.")
            return
        }
        actionInFlight = true
        audio.requestMicPermission { [weak self] granted in
            guard let self = self else { return }
            self.actionInFlight = false
            guard self.mode == .idle else { return }
            if !granted {
                self.log("ERROR: Microphone permission denied. Enable it in Settings > Group Intercom.")
            }
            self.startScan()
        }
    }

    private func startScan() {
        mode = .scanning
        foundGroups = []
        seenDeviceIds = []
        devicesSeen = 0
        centralManager.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        log("Scanning for groups… keep the host phone close.")
        scanDeadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.mode == .scanning else { return }
            self.stopScan()
            if self.foundGroups.isEmpty {
                self.mode = .idle
                self.log("No group found. Check the host tapped Create Group and phones are close, then tap Join Group again.")
            } else {
                self.log("Scan finished. Tap a group above to join.")
                self.mode = .idle
            }
        }
        scanDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
        // Expire stale groups while scanning: a host that left/recreated
        // must not stay tappable (phones joined different sessions).
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self = self, self.mode == .scanning else {
                timer.invalidate()
                return
            }
            let cutoff = Date().addingTimeInterval(-7)
            self.foundGroups.removeAll { $0.lastSeen < cutoff }
        }
    }

    private func stopScan() {
        if centralManager.isScanning {
            centralManager.stopScan()
        }
        scanDeadline?.cancel()
        scanDeadline = nil
    }

    func join(_ group: FoundGroup) {
        guard mode == .idle || mode == .scanning else { return }
        stopScan()
        mode = .joining
        welcomed = false
        helloStarted = false
        audioSubscribed = false
        controlSubscribed = false
        floorRequested = false
        lastRxSeq = [:]
        txPackets = 0; rxPackets = 0; txDropped = 0; rxMissing = 0
        peerVersionWarned = false
        audio.resetAudioStats()
        rxLoggedOnce = false; txDropLoggedOnce = false
        groupCode = group.code
        connectedSince = nil
        lastRSSI = nil
        foundGroups = []
        audioCharacteristic = nil
        controlCharacteristic = nil
        lastHostMessageAt = Date()
        myId = -1
        speakerId = IntercomProtocol.noSpeaker
        members = []
        let peripheral = group.peripheral
        hostPeripheral = peripheral
        peripheral.delegate = self
        audio.activateSession()
        startHeartbeat()
        log("Connecting to \(group.name)'s group…"
            + (group.code.isEmpty ? "" : " Code \(group.code)"))
        centralManager.connect(peripheral, options: nil)

        joinDeadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.mode == .joining else { return }
            self.log("ERROR: Join timed out. Move closer to the host and tap Join Group again.")
            self.leaveGroup(silent: true)
        }
        joinDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    // MARK: - Leave

    func leaveGroup(silent: Bool = false) {
        latchLocked = false
        micMuted = false
        callCaptureActive = false
        callWantFloor = false
        preRoll = []
        voiceRun = 0
        waitHint = nil
        micLevel = 0
        connectedSince = nil
        lastRSSI = nil
        stopSpeakingLocally()
        pttHeld = false
        floorRequested = false
        helloTimer?.invalidate()
        helloTimer = nil
        floorRetryTimer?.invalidate()
        floorRetryTimer = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        joinDeadline?.cancel()
        stopScan()
        hostGeneration += 1
        wantAdvertise = false

        if mode == .client || mode == .joining {
            if let peripheral = hostPeripheral {
                if mode == .client {
                    sendControlToHost(IntercomProtocol.msgBye)
                }
                // Give BYE a moment to leave before cancelling (v1.2
                // cancelled instantly, leaving a ghost member on host).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    if self?.hostPeripheral?.identifier != peripheral.identifier {
                        self?.centralManager.cancelPeripheralConnection(peripheral)
                    }
                }
                peripheral.delegate = nil
            }
        }
        if mode == .hosting {
            peripheralManager.stopAdvertising()
            broadcastControl(IntercomProtocol.msgSpeaker + "|-1")
            // Let the final broadcast flush before dropping the service.
            let manager = peripheralManager!
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                manager.removeAllServices()
            }
            serviceAdded = false
            mutableAudioChar = nil
            mutableControlChar = nil
            hostClients = [:]
            pendingControlNotifies = []
            burstDeadline?.cancel()
        }
        hostPeripheral = nil
        audioCharacteristic = nil
        controlCharacteristic = nil
        welcomed = false
        helloStarted = false
        audioSubscribed = false
        controlSubscribed = false
        lastRxSeq = [:]
        seenDeviceIds = []
        devicesSeen = 0
        mode = .idle
        myId = -1
        speakerId = IntercomProtocol.noSpeaker
        members = []
        foundGroups = []
        groupCode = ""
        audio.deactivateSession()
        if !silent {
            log("You left the group.")
        }
    }

    // MARK: - Heartbeat (v1.3)

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(
            withTimeInterval: IntercomProtocol.heartbeatSeconds, repeats: true
        ) { [weak self] _ in
            guard let self = self else { return }
            if self.mode == .client {
                self.hostPeripheral?.readRSSI()
                self.sendControlToHost(IntercomProtocol.msgPing)
                if let last = self.lastHostMessageAt,
                   Date().timeIntervalSince(last) > IntercomProtocol.linkTimeoutSeconds {
                    self.log("ERROR: Connection to the group was lost (host stopped responding). Tap Join Group to rejoin.")
                    self.leaveGroup(silent: true)
                }
            } else if self.mode == .hosting {
                let cutoff = Date().addingTimeInterval(
                    -IntercomProtocol.linkTimeoutSeconds)
                let stale = self.hostClients.values.filter {
                    $0.id > 0 && $0.lastSeen < cutoff
                }
                for client in stale {
                    self.log("\(client.name) stopped responding and was removed. They can tap Join Group again.")
                    self.removeHostClient(client.central.identifier, reason: "left")
                }
            }
        }
    }

    // MARK: - Push to talk

    func pttPressed() {
        guard talkMode == .ptt else { return }
        guard !pttHeld else { return }
        pttHeld = true
        if micMuted {
            log("Mic muted — unmute to talk")
            return
        }
        switch mode {
        case .idle, .scanning, .joining:
            log("Create a group or join one first, then hold this button to talk.")
        case .hosting:
            if speakerId == IntercomProtocol.noSpeaker {
                setSpeakerAsHost(IntercomProtocol.hostId)
                startSpeakingLocally()
            } else if speakerId != IntercomProtocol.hostId {
                log("Someone else is talking. Wait for them to finish.")
            }
        case .client:
            if myId < 0 {
                log("Still connecting to the group. Wait for 'You joined the group'.")
            } else if speakerId == myId {
                startSpeakingLocally()
            } else if speakerId == IntercomProtocol.noSpeaker {
                floorRequested = true
                sendControlToHost(IntercomProtocol.msgFloorReq)
                log("Asking the host for permission to talk…")
                startFloorRetry()
            } else {
                log("Someone else is talking. Wait for them to finish.")
            }
        }
    }

    private func startFloorRetry() {
        floorRetryTimer?.invalidate()
        let interval: TimeInterval = talkMode == .call ? 0.8 : 1.5
        floorRetryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) {
            [weak self] timer in
            guard let self = self, self.mode == .client,
                  self.pttHeld || self.callWantFloor,
                  self.floorRequested, !self.iAmSpeaking,
                  self.speakerId == IntercomProtocol.noSpeaker else {
                timer.invalidate()
                return
            }
            self.sendControlToHost(IntercomProtocol.msgFloorReq)
        }
    }

    func pttReleased() {
        // Latched TX survives the finger lifting off the button.
        guard !latchLocked else { return }
        guard pttHeld else { return }
        pttHeld = false
        floorRetryTimer?.invalidate()
        floorRetryTimer = nil
        switch mode {
        case .hosting:
            if iAmSpeaking {
                stopSpeakingLocally()
                if speakerId == IntercomProtocol.hostId {
                    setSpeakerAsHost(IntercomProtocol.noSpeaker)
                }
                log("You finished talking. Someone else can talk now.")
            }
        case .client:
            if iAmSpeaking {
                stopSpeakingLocally()
                sendControlToHost(IntercomProtocol.msgFloorRel)
                log("You finished talking. Someone else can talk now.")
            } else if floorRequested || speakerId == myId {
                // Also release a floor granted just as the button came up,
                // otherwise it stays stuck on us and blocks the group.
                floorRequested = false
                sendControlToHost(IntercomProtocol.msgFloorRel)
            }
        default:
            break
        }
    }

    /// Hands-free latch: on = same as holding PTT (reuses pttPressed),
    /// off = same as releasing it (reuses pttReleased).
    func toggleLatch() {
        guard talkMode == .ptt else { return }
        if latchLocked {
            latchLocked = false
            pttReleased()
            log("Latch off.")
            return
        }
        if micMuted {
            log("Mic muted — unmute to talk")
            return
        }
        guard inGroup else {
            // Let pttPressed explain, then clear the held flag again.
            pttPressed()
            pttReleased()
            return
        }
        latchLocked = true
        pttPressed()
        if iAmSpeaking || floorRequested {
            log("Latch locked — hands-free. Tap Latch again to stop.")
        }
    }

    /// Mic mute (both modes): muting mid-talk releases the floor
    /// cleanly and, in Call mode, closes the open mic capture too.
    /// Unmuting in Call mode reopens the mic so VAD works again.
    func toggleMicMute() {
        if micMuted {
            micMuted = false
            if talkMode == .call && inGroup {
                startCallCapture()
                log("Mic live — Call mode, just talk.")
            } else {
                log("Mic live. Hold the button to talk.")
            }
            return
        }
        micMuted = true
        latchLocked = false
        releaseFloorNow()
        stopCallCapture()
        log("Mic muted — unmute to talk")
    }

    // MARK: - Call Mode (v1.6)

    /// Switch Call <-> Push to Talk. The floor is always released
    /// cleanly first, so a switch can never leave the group stuck
    /// on this phone or the mic open in PTT mode.
    func setTalkMode(_ newMode: TalkMode) {
        guard newMode != talkMode else { return }
        latchLocked = false
        releaseFloorNow()
        talkMode = newMode
        if newMode == .call {
            if inGroup && !micMuted {
                startCallCapture()
                log("Call mode: mic is open — just talk. One person at a time.")
            } else {
                log("Call mode selected. Create or join a group, then just talk.")
            }
        } else {
            stopCallCapture()
            log("Push to Talk mode: hold the button to talk.")
        }
    }

    /// Stop talking and give the floor back, whichever role/mode.
    /// Also cancels a pending floor request (a late grant is handed
    /// straight back by the SPEAKER handler).
    private func releaseFloorNow() {
        let wasRequested = floorRequested
        let wasHeld = pttHeld
        pttHeld = false
        callWantFloor = false
        floorRequested = false
        preRoll = []
        voiceRun = 0
        waitHint = nil
        floorRetryTimer?.invalidate()
        floorRetryTimer = nil
        if iAmSpeaking {
            stopSpeakingLocally()
        }
        if mode == .hosting, speakerId == IntercomProtocol.hostId {
            setSpeakerAsHost(IntercomProtocol.noSpeaker)
        } else if mode == .client,
                  speakerId == myId || wasRequested || wasHeld {
            sendControlToHost(IntercomProtocol.msgFloorRel)
        }
    }

    /// Open the mic for VAD listening (Call mode, in a group, unmuted).
    /// Capture runs whether or not we hold the floor; chunks are only
    /// SENT while we hold it (see handleMicChunk), so nobody hears
    /// this phone while someone else is talking.
    private func startCallCapture() {
        guard talkMode == .call, inGroup, !micMuted else { return }
        if audio.startMic() {
            callCaptureActive = true
        } else {
            callCaptureActive = false
            log("ERROR: Microphone did not start for Call mode. Check the microphone permission (Run Check).")
        }
    }

    private func stopCallCapture() {
        callCaptureActive = false
        micLevel = 0
        if !iAmSpeaking {
            audio.stopMic()
        }
    }

    /// Ask for the floor because VAD heard speech. Never asks while
    /// someone else holds the floor (echo + fairness): the caller
    /// shows "Wait — X is talking" instead; the mic-chunk VAD then
    /// retries once the floor frees and the echo guard has passed.
    private func requestCallFloor() {
        guard talkMode == .call, inGroup, !micMuted, !iAmSpeaking else { return }
        if mode == .hosting {
            guard members.count > 1 else { return } // nobody to hear yet
            if speakerId == IntercomProtocol.noSpeaker {
                setSpeakerAsHost(IntercomProtocol.hostId)
                startSpeakingLocally()
            }
        } else if mode == .client {
            if speakerId == myId {
                startSpeakingLocally()
            } else if speakerId == IntercomProtocol.noSpeaker, !floorRequested {
                floorRequested = true
                sendControlToHost(IntercomProtocol.msgFloorReq)
                startFloorRetry()
            }
        }
    }

    /// RMS level of one 40 ms chunk (Int16 scale).
    private func chunkLevel(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for sample in samples {
            let v = Double(sample)
            sum += v * v
        }
        return (sum / Double(samples.count)).squareRoot()
    }

    /// Every captured chunk lands here (main queue). PTT: send only
    /// while speaking, as before. Call: VAD decides — speech above an
    /// adaptive threshold requests the floor, a ~200 ms pre-roll ring
    /// keeps the first syllable, and 700 ms of silence (hangover)
    /// releases the floor so replies are not clipped.
    private func handleMicChunk(_ samples: [Int16]) {
        let now = Date()
        if talkMode == .call {
            let level = chunkLevel(samples)
            let shownLevel = min(1.0, level / 9000.0)
            if abs(shownLevel - micLevel) > 0.03 {
                micLevel = shownLevel
            }
            let threshold = max(550.0, noiseFloor * 3.5)
            if level < 400 {
                noiseFloor = min(1200, max(80, noiseFloor * 0.95 + level * 0.05))
            }
            if iAmSpeaking {
                if level > threshold {
                    lastVoiceAt = now
                } else if now.timeIntervalSince(lastVoiceAt) > 0.7,
                          !pttHeld, !latchLocked {
                    releaseFloorNow() // hangover over: floor is free
                    return
                }
                sendChunkNow(samples)
                return
            }
            guard inGroup, !micMuted else { return }
            if someoneElseTalking {
                // Echo guard: never buffer or request over the other
                // speaker — our mic is hearing their voice right now.
                // Only a clearly louder voice than the speaker output
                // counts as "I want to talk" for the Wait hint.
                preRoll = []
                if level > max(1400.0, threshold * 2.2) {
                    lastVoiceAt = now
                    voiceRun += 1
                    if voiceRun >= 2 {
                        callWantFloor = true
                        let name = members.first { $0.id == speakerId }?.name
                            ?? "Someone"
                        waitHint = "Wait — \(name) is talking"
                    }
                } else {
                    voiceRun = 0
                    if now.timeIntervalSince(lastVoiceAt) > 1.0 {
                        waitHint = nil
                        callWantFloor = false
                    }
                }
                return
            }
            // Floor free (or grant pending): keep the last ~200 ms so
            // the start of the sentence is not lost while the floor
            // request crosses the BLE link.
            preRoll.append(samples)
            if preRoll.count > 5 {
                preRoll.removeFirst(preRoll.count - 5)
            }
            if level > threshold {
                lastVoiceAt = now
                voiceRun += 1
                if voiceRun >= 2 {
                    callWantFloor = true
                    waitHint = nil
                    // Short echo guard after the other person stops:
                    // their last words may still be playing here.
                    if now.timeIntervalSince(lastRemoteEndAt) > 0.35 {
                        requestCallFloor()
                    }
                }
            } else {
                voiceRun = 0
                if callWantFloor,
                   now.timeIntervalSince(lastVoiceAt) > 0.7 {
                    // Went quiet before the grant arrived: give up so
                    // a late grant is handed straight back.
                    callWantFloor = false
                    floorRequested = false
                    waitHint = nil
                    floorRetryTimer?.invalidate()
                    floorRetryTimer = nil
                } else if waitHint != nil,
                          now.timeIntervalSince(lastVoiceAt) > 1.0 {
                    waitHint = nil
                }
            }
            return
        }
        if iAmSpeaking {
            sendChunkNow(samples)
        }
    }

    private func startSpeakingLocally() {
        guard !iAmSpeaking else { return }
        encoder.reset()
        firstPacketOfBurst = true
        updatePacketSize()
        // Call mode capture is already running for VAD; restarting it
        // would drop the pre-roll and re-activate the session per burst.
        if !callCaptureActive {
            guard audio.startMic() else {
                log("ERROR: Microphone did not start. Check the microphone permission (Run Check), then try again.")
            if mode == .hosting, speakerId == IntercomProtocol.hostId {
                setSpeakerAsHost(IntercomProtocol.noSpeaker)
            } else if mode == .client {
                floorRequested = false
                sendControlToHost(IntercomProtocol.msgFloorRel)
            }
            return
            }
        }
        iAmSpeaking = true
        txStartedAt = Date()
        lastVoiceAt = Date()
        // Flush the ~200 ms pre-roll first so the sentence start is
        // heard, then live chunks follow through handleMicChunk.
        if talkMode == .call, !preRoll.isEmpty {
            let buffered = preRoll
            preRoll = []
            for chunk in buffered {
                sendChunkNow(chunk)
            }
        }
        if talkMode == .ptt {
            if members.count <= 1 {
                log("You are talking, but nobody else has joined yet.")
            } else {
                log("You are talking — the group can hear you.")
            }
        }
    }

    private func stopSpeakingLocally() {
        if iAmSpeaking {
            // Call mode keeps capture running for VAD; only the
            // sending stops. PTT closes the mic as before.
            if !callCaptureActive {
                audio.stopMic()
            }
            iAmSpeaking = false
        }
        txStartedAt = nil
    }

    // MARK: - Audio packet send/receive

    private func updatePacketSize() {
        var mtu = 247
        if mode == .client || mode == .joining, let peripheral = hostPeripheral {
            let maxWrite = peripheral.maximumWriteValueLength(for: .withoutResponse)
            if maxWrite > 0 { mtu = maxWrite + 3 }
        } else if mode == .hosting {
            let lengths = hostClients.values
                .filter { $0.subscribedAudio }
                .map { $0.central.maximumUpdateValueLength }
            if let smallest = lengths.min(), smallest > 0 {
                mtu = smallest + 3
            }
        }
        audio.samplesPerPacket = IntercomProtocol.samplesPerPacket(mtu: mtu)
        if mtu != mtuValue {
            mtuValue = mtu
            if inGroup || mode == .joining {
                log("Link MTU \(mtu)."
                    + (mtu < 100
                        ? " WARNING: very small packet size — voice may chop. Move closer and rejoin."
                        : ""))
            }
        }
    }

    private func sendChunkNow(_ samples: [Int16]) {
        guard iAmSpeaking, myId >= 0 else { return }
        let snapPredictor = encoder.predictor
        let snapIndex = encoder.index
        let payload = encoder.encodeBlock(samples)
        let packet = IntercomProtocol.buildAudioPacket(
            senderId: myId, seq: txSeq, talkStart: firstPacketOfBurst,
            predictor: snapPredictor, index: snapIndex, adpcm: payload)
        firstPacketOfBurst = false
        txSeq = (txSeq + 1) & 0xFFFF

        if mode == .hosting {
            if notifyAudio(packet, to: nil) { // all subscribed clients
                txPackets += 1
            }
        } else if mode == .client,
                  let peripheral = hostPeripheral,
                  let characteristic = audioCharacteristic {
            let maxWrite = peripheral.maximumWriteValueLength(for: .withoutResponse)
            if maxWrite > 0, packet.count > maxWrite {
                txDropped += 1
                if !txDropLoggedOnce {
                    txDropLoggedOnce = true
                    log("WARNING: Voice packet too large for this Bluetooth link (\(packet.count) > \(maxWrite) bytes). Rejoining usually fixes the packet size.")
                    updatePacketSize()
                }
            } else if peripheral.canSendWriteWithoutResponse {
                peripheral.writeValue(packet, for: characteristic, type: .withoutResponse)
                txPackets += 1
            } else {
                // Queue full: drop (next packet decodes independently)
                // but COUNT it — v1.2 dropped silently while the UI
                // said "You are talking".
                txDropped += 1
                if !txDropLoggedOnce {
                    txDropLoggedOnce = true
                    log("WARNING: Bluetooth is busy, some voice packets are dropping. Move closer to the host.")
                }
            }
        }
    }

    private func handleIncomingAudio(_ data: Data) {
        guard let header = IntercomProtocol.parseAudioPacket(data) else { return }
        if header.senderId == myId { return }
        if header.talkStart {
            audio.notifyBurstStart()
        }
        if !header.talkStart, let last = lastRxSeq[header.senderId] {
            if !IntercomProtocol.seqNewer(header.seq, than: last) {
                return // duplicate / out of order
            }
            let gap = (header.seq - last) & 0xFFFF
            if gap > 1 && gap < 32768 {
                // Lost packets: count them, grow the jitter buffer,
                // and fill their time with silence (concealment) so
                // the voice does not chop or speed up (v1.5).
                rxMissing += gap - 1
                audio.notePacketLoss()
                for _ in 0..<min(gap - 1, 4) {
                    audio.play(pcm: [Int16](
                        repeating: 0, count: lastRxFrameSamples))
                }
            }
        }
        lastRxSeq[header.senderId] = header.seq
        rxPackets += 1
        if !rxLoggedOnce {
            rxLoggedOnce = true
            log("Voice received ✓ Someone is talking to you.")
        }
        decoder.setState(predictor: header.predictor, index: header.index)
        let pcm = decoder.decodeBlock(header.payload)
        lastRxFrameSamples = pcm.count
        if audio.play(pcm: pcm) {
            rxMissing += 1 // playback queue dropped oldest: count it
        }
    }

    private func stateText(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "ON"
        case .poweredOff: return "OFF"
        case .unauthorized: return "not allowed (check Settings > Group Intercom > Bluetooth)"
        case .unsupported: return "not supported on this device"
        case .resetting: return "restarting"
        case .unknown: return "starting"
        @unknown default: return "unknown"
        }
    }
}

// MARK: - Central (client) delegate

extension IntercomViewModel: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothStateText = stateText(central.state)
        if central.state != .poweredOn {
            foundGroups = []
            if mode == .scanning || mode == .joining || mode == .client {
                log("ERROR: Bluetooth turned \(stateText(central.state)). Group connection lost.")
                leaveGroup(silent: true)
            }
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        if !seenDeviceIds.contains(peripheral.identifier) {
            seenDeviceIds.insert(peripheral.identifier)
            devicesSeen = seenDeviceIds.count
        }
        guard mode == .scanning else { return }
        var rawLabel: String? = nil
        if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            rawLabel = IntercomProtocol.hostName(fromManufacturerData: mfg)
        }
        if rawLabel == nil,
           let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
           !local.isEmpty {
            rawLabel = local
        }
        if rawLabel == nil, let pname = peripheral.name, !pname.isEmpty {
            rawLabel = pname
        }
        let parsed = IntercomProtocol.parseAdvertisedHost(rawLabel ?? "")
        let rssi = RSSI.intValue
        // Update the existing entry (name/code often arrive only in the
        // scan response, after a first nameless advertisement — v1.2
        // froze "Infinix…"/"Nearby" forever) and keep ONE button per
        // session code even if the Bluetooth address rotates.
        if let idx = foundGroups.firstIndex(where: {
            $0.id == peripheral.identifier
                || (!parsed.code.isEmpty && $0.code == parsed.code)
        }) {
            if rssi >= foundGroups[idx].rssi - 15 {
                foundGroups[idx].id = peripheral.identifier
                foundGroups[idx].peripheral = peripheral
            }
            if !parsed.name.isEmpty { foundGroups[idx].name = parsed.name }
            if !parsed.code.isEmpty { foundGroups[idx].code = parsed.code }
            foundGroups[idx].rssi = rssi
            foundGroups[idx].lastSeen = Date()
            return
        }
        let displayName = parsed.name.isEmpty ? "Nearby" : parsed.name
        foundGroups.append(FoundGroup(
            id: peripheral.identifier, name: displayName, code: parsed.code,
            rssi: rssi, lastSeen: Date(), peripheral: peripheral))
        log("Group found ✓ Tap 'Join \(displayName)'s group"
            + (parsed.code.isEmpty ? "" : " · Code \(parsed.code)") + "' to join.")
    }

    func centralManager(_ central: CBCentralManager,
                        didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == hostPeripheral?.identifier else { return }
        log("Bluetooth connected ✓ Checking group services…")
        updatePacketSize()
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral.identifier == hostPeripheral?.identifier else { return }
        log("ERROR: Could not connect\(error.map { ": \($0.localizedDescription)" } ?? ""). Move closer and tap Join Group again.")
        leaveGroup(silent: true)
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral.identifier == hostPeripheral?.identifier else { return }
        if mode == .client || mode == .joining {
            log("Disconnected from the group. Tap Join Group to rejoin.")
            leaveGroup(silent: true)
        }
    }
}

extension IntercomViewModel: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverServices error: Error?) {
        guard peripheral.identifier == hostPeripheral?.identifier else { return }
        guard error == nil,
              let service = peripheral.services?.first(where: { $0.uuid == serviceUUID })
        else {
            log("ERROR: Group services not found on that device.")
            leaveGroup(silent: true)
            return
        }
        peripheral.discoverCharacteristics([audioUUID, controlUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard peripheral.identifier == hostPeripheral?.identifier else { return }
        guard error == nil, let characteristics = service.characteristics else {
            log("ERROR: Could not check group services. Tap Join Group and try again.")
            leaveGroup(silent: true)
            return
        }
        for characteristic in characteristics {
            if characteristic.uuid == audioUUID {
                audioCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            } else if characteristic.uuid == controlUUID {
                controlCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        guard audioCharacteristic != nil, controlCharacteristic != nil else {
            log("ERROR: That device is not a Group Intercom host.")
            leaveGroup(silent: true)
            return
        }
        log("Group services found ✓ Turning on messages…")
        updatePacketSize()
        // HELLO starts when BOTH notification subscriptions are confirmed
        // (didUpdateNotificationStateFor). Fallback so a stack that never
        // confirms cannot hang the join forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, !self.helloStarted,
                  self.mode == .joining else { return }
            self.log("WARNING: Message setup is slow. Joining anyway…")
            self.beginHello()
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral.identifier == hostPeripheral?.identifier else { return }
        if let error = error {
            log("WARNING: Turning on messages hit a problem (\(error.localizedDescription)). Retrying…")
            peripheral.setNotifyValue(true, for: characteristic)
            return
        }
        if characteristic.uuid == audioUUID {
            audioSubscribed = characteristic.isNotifying
        } else if characteristic.uuid == controlUUID {
            controlSubscribed = characteristic.isNotifying
        }
        if audioSubscribed && controlSubscribed {
            beginHello()
        }
    }

    private func beginHello() {
        guard !helloStarted, mode == .joining || mode == .client else { return }
        helloStarted = true
        log("Messages on ✓ Saying hello to the host…")
        startHelloRetries()
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber,
                    error: Error?) {
        guard peripheral.identifier == hostPeripheral?.identifier,
              error == nil else { return }
        lastRSSI = RSSI.intValue
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        // Write queue drained; mic packets flow again on the next chunk.
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral.identifier == hostPeripheral?.identifier else { return }
        guard error == nil, let data = characteristic.value else { return }
        if characteristic.uuid == audioUUID {
            handleIncomingAudio(data)
        } else if characteristic.uuid == controlUUID {
            handleControlFromHost(IntercomProtocol.decodeControl(data))
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let error = error, characteristic.uuid == controlUUID {
            log("Warning: message to host failed (\(error.localizedDescription)). Retrying…")
        }
    }

    // MARK: Client control

    private func startHelloRetries() {
        sendHello()
        helloTimer?.invalidate()
        helloTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) {
            [weak self] _ in
            guard let self = self, !self.welcomed,
                  self.mode == .joining || self.mode == .client else { return }
            self.sendHello()
        }
    }

    private func sendHello() {
        sendControlToHost(IntercomProtocol.msgHello + "|" + cachedName
                          + "|" + IntercomProtocol.appVersion)
    }

    func sendControlToHost(_ message: String) {
        guard let peripheral = hostPeripheral,
              let characteristic = controlCharacteristic else { return }
        peripheral.writeValue(
            IntercomProtocol.encodeControl(message),
            for: characteristic, type: .withResponse)
    }

    private func handleControlFromHost(_ message: String) {
        guard mode == .joining || mode == .client else { return }
        lastHostMessageAt = Date()
        let parts = message.split(separator: "|", omittingEmptySubsequences: false)
            .map(String.init)
        guard let cmd = parts.first else { return }
        switch cmd {
        case IntercomProtocol.msgWelcome:
            guard parts.count > 1, let id = Int(parts[1]),
                  id >= 1, id < IntercomProtocol.maxMembers else {
                log("Warning: bad WELCOME from host.")
                return
            }
            myId = id
            welcomed = true
            helloTimer?.invalidate()
            helloTimer = nil
            joinDeadline?.cancel()
            mode = .client
            let hostName = parts.count > 2 ? parts[2] : "host"
            if parts.count > 3, IntercomProtocol.isGroupCode(parts[3]) {
                groupCode = parts[3]
            }
            if !peerVersionWarned {
                peerVersionWarned = true
                warnPeerVersion(parts.count > 4 ? parts[4] : "",
                                "The host phone")
            }
            updatePacketSize()
            if connectedSince == nil { connectedSince = Date() }
            startCallCapture()
            log("You joined the group ✓ (host: \(hostName)"
                + (groupCode.isEmpty ? "" : ", Code \(groupCode)")
                + ", MTU \(mtuValue))")
        case IntercomProtocol.msgRoster:
            guard parts.count > 1 else { return }
            var parsed: [Member] = []
            for entry in parts[1].split(separator: ",") {
                let pair = entry.split(separator: ":", maxSplits: 1).map(String.init)
                if pair.count == 2, let id = Int(pair[0]) {
                    parsed.append(Member(id: id, name: pair[1]))
                }
            }
            members = parsed
        case IntercomProtocol.msgSpeaker:
            guard parts.count > 1, let id = Int(parts[1]) else { return }
            if id == IntercomProtocol.noSpeaker,
               speakerId != IntercomProtocol.noSpeaker, speakerId != myId {
                audio.notifyBurstEnd()
                logAudioStats("after talk")
                lastRemoteEndAt = Date() // Call mode echo guard
            } else if id != IntercomProtocol.noSpeaker, id != myId {
                audio.notifyBurstStart()
            }
            speakerId = id
            if id == myId {
                if pttHeld || callWantFloor {
                    floorRequested = false
                    waitHint = nil
                    startSpeakingLocally()
                } else {
                    // Grant arrived after release: give the floor back.
                    sendControlToHost(IntercomProtocol.msgFloorRel)
                }
            } else {
                if iAmSpeaking { stopSpeakingLocally() }
                if id == IntercomProtocol.noSpeaker {
                    let stillTalking = Date().timeIntervalSince(lastVoiceAt) < 0.8
                    if pttHeld {
                        floorRequested = true
                        waitHint = nil
                        sendControlToHost(IntercomProtocol.msgFloorReq)
                        startFloorRetry()
                    } else if callWantFloor && stillTalking {
                        // Call mode retry: still speaking when the
                        // floor freed. handleMicChunk re-requests
                        // after the 350 ms echo guard, so the other
                        // speaker's tail is not sent back to them.
                        waitHint = nil
                    } else {
                        callWantFloor = false
                        waitHint = nil
                        if talkMode == .ptt {
                            log("Nobody is talking. Hold the button to talk.")
                        }
                    }
                } else {
                    floorRequested = false
                    if let member = members.first(where: { $0.id == id }) {
                        if talkMode == .ptt {
                            log("\(member.name) is talking…")
                        }
                        if callWantFloor {
                            waitHint = "Wait — \(member.name) is talking"
                        }
                    }
                }
            }
        case IntercomProtocol.msgPong:
            break // heartbeat reply; liveness updated above
        case IntercomProtocol.msgDenied:
            // SPEAKER|-1 re-requests if still held / still talking.
            floorRequested = false
            floorRetryTimer?.invalidate()
            floorRetryTimer = nil
            if talkMode == .call, callWantFloor,
               let member = members.first(where: { $0.id == speakerId }) {
                waitHint = "Wait — \(member.name) is talking"
            } else if talkMode == .ptt {
                log("Someone else is talking. Wait for them to finish.")
            }
        default:
            break
        }
    }
}

// MARK: - Peripheral (host) delegate

extension IntercomViewModel: CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        bluetoothStateText = stateText(peripheral.state)
        if peripheral.state != .poweredOn, mode == .hosting {
            log("ERROR: Bluetooth turned \(stateText(peripheral.state)). Group closed.")
            leaveGroup(silent: true)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           didAdd service: CBService,
                           error: Error?) {
        if mode != .hosting {
            // Left before the service landed: do not leave a phantom
            // service/flag behind for the next Create (v1.2 bug).
            peripheral.removeAllServices()
            serviceAdded = false
            wantAdvertise = false
            mutableAudioChar = nil
            mutableControlChar = nil
            return
        }
        if let error = error {
            log("ERROR: Could not create group service: \(error.localizedDescription)")
            leaveGroup(silent: true)
            return
        }
        serviceAdded = true
        if wantAdvertise && mode == .hosting {
            wantAdvertise = false
            startAdvertising()
        }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager,
                                              error: Error?) {
        if let error = error {
            log("ERROR: Could not advertise group: \(error.localizedDescription)")
            leaveGroup(silent: true)
            return
        }
        if mode == .hosting {
            log("Group created ✓ Code \(groupCode) — now tap Join Group on the other phones.")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        var client = hostClients[central.identifier]
            ?? HostClient(central: central)
        client.central = central
        if characteristic.uuid == audioUUID { client.subscribedAudio = true }
        if characteristic.uuid == controlUUID { client.subscribedControl = true }
        client.lastSeen = Date()
        hostClients[central.identifier] = client
        updatePacketSize()
        flushPendingControlNotifies()
        if characteristic.uuid == controlUUID, client.id > 0 {
            // Client may have HELLOed before subscribing and missed the
            // first WELCOME/ROSTER/SPEAKER. Resend all three now.
            sendControl(IntercomProtocol.msgWelcome + "|\(client.id)|"
                        + cachedName + "|" + groupCode + "|"
                        + IntercomProtocol.appVersion, to: [central])
            broadcastRoster()
            broadcastControl(IntercomProtocol.msgSpeaker + "|\(speakerId)")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard var client = hostClients[central.identifier] else { return }
        if characteristic.uuid == audioUUID { client.subscribedAudio = false }
        if characteristic.uuid == controlUUID { client.subscribedControl = false }
        hostClients[central.identifier] = client
        if !client.subscribedAudio && !client.subscribedControl {
            removeHostClient(central.identifier, reason: "left")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            let data = request.value ?? Data()
            if request.characteristic.uuid == controlUUID {
                // Respond first so the client's write completes promptly.
                peripheral.respond(to: request, withResult: .success)
                handleControlFromClient(
                    central: request.central,
                    message: IntercomProtocol.decodeControl(data))
            } else if request.characteristic.uuid == audioUUID {
                handleAudioFromClient(central: request.central, data: data)
            }
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        flushPendingControlNotifies()
    }

    // MARK: Host control / floor

    private func handleControlFromClient(central: CBCentral, message: String) {
        guard mode == .hosting else { return }
        let parts = message.split(separator: "|", omittingEmptySubsequences: false)
            .map(String.init)
        guard let cmd = parts.first else { return }

        var client = hostClients[central.identifier] ?? HostClient(central: central)
        client.central = central
        client.lastSeen = Date()
        if client.id > 0 { hostClients[central.identifier] = client }

        switch cmd {
        case IntercomProtocol.msgHello:
            let name = IntercomProtocol.sanitizeName(parts.count > 1 ? parts[1] : nil)
            client.appVersion = parts.count > 2 ? parts[2] : ""
            if !client.versionWarned {
                client.versionWarned = true
                warnPeerVersion(client.appVersion, name)
            }
            if client.id < 0 {
                let used = Set(hostClients.values.map { $0.id })
                guard let freeId = (1..<IntercomProtocol.maxMembers)
                    .first(where: { !used.contains($0) }) else {
                    log("Group is full (6 members). \(name) could not join.")
                    return
                }
                client.id = freeId
                client.name = name
                hostClients[central.identifier] = client
                log("\(name) joined the group ✓")
            } else {
                client.name = name
                hostClients[central.identifier] = client
            }
            // WELCOME only to this client; roster + speaker to everyone.
            sendControl(IntercomProtocol.msgWelcome + "|\(client.id)|"
                        + cachedName + "|" + groupCode + "|"
                        + IntercomProtocol.appVersion,
                        to: [central])
            broadcastRoster()
            broadcastControl(IntercomProtocol.msgSpeaker + "|\(speakerId)")
            updatePacketSize()

        case IntercomProtocol.msgPing:
            if client.id > 0 {
                sendControl(IntercomProtocol.msgPong, to: [central])
            }
        case IntercomProtocol.msgFloorReq:
            guard client.id > 0 else { return } // HELLO first
            hostClients[central.identifier] = client
            if speakerId == client.id {
                sendControl(IntercomProtocol.msgSpeaker + "|\(speakerId)", to: [central])
            } else if speakerId == IntercomProtocol.noSpeaker {
                setSpeakerAsHost(client.id)
            } else {
                sendControl(IntercomProtocol.msgDenied, to: [central])
                sendControl(IntercomProtocol.msgSpeaker + "|\(speakerId)", to: [central])
            }

        case IntercomProtocol.msgFloorRel:
            if client.id > 0, speakerId == client.id {
                setSpeakerAsHost(IntercomProtocol.noSpeaker)
            }

        case IntercomProtocol.msgBye:
            removeHostClient(central.identifier, reason: "left")

        default:
            break
        }
    }

    private func handleAudioFromClient(central: CBCentral, data: Data) {
        guard mode == .hosting,
              var client = hostClients[central.identifier],
              client.id > 0,
              speakerId == client.id,
              let header = IntercomProtocol.parseAudioPacket(data),
              header.senderId == client.id else { return }
        client.lastSeen = Date()
        hostClients[central.identifier] = client
        // Play locally and relay to every other subscribed client.
        handleIncomingAudio(data)
        let others = hostClients.values
            .filter { $0.central.identifier != central.identifier && $0.subscribedAudio }
            .map { $0.central }
        if !others.isEmpty {
            notifyAudio(data, to: others)
        }
    }

    private func removeHostClient(_ identifier: UUID, reason: String) {
        guard let client = hostClients.removeValue(forKey: identifier) else { return }
        if client.id >= 0 {
            if speakerId == client.id {
                setSpeakerAsHost(IntercomProtocol.noSpeaker)
            }
            log("\(client.name.isEmpty ? "A member" : client.name) \(reason) the group.")
            broadcastRoster()
            updatePacketSize()
        }
    }

    func setSpeakerAsHost(_ id: Int) {
        if id == IntercomProtocol.noSpeaker,
           speakerId != IntercomProtocol.noSpeaker,
           speakerId != IntercomProtocol.hostId {
            audio.notifyBurstEnd()
            logAudioStats("after talk")
            lastRemoteEndAt = Date() // Call mode echo guard
        } else if id != IntercomProtocol.noSpeaker,
                  id != IntercomProtocol.hostId {
            audio.notifyBurstStart()
        }
        speakerId = id
        if id != IntercomProtocol.noSpeaker,
           id != IntercomProtocol.hostId, callWantFloor,
           let member = members.first(where: { $0.id == id }) {
            waitHint = "Wait — \(member.name) is talking"
        }
        broadcastControl(IntercomProtocol.msgSpeaker + "|\(id)")
        burstDeadline?.cancel()
        if id != IntercomProtocol.noSpeaker {
            // One burst max 60 seconds, then floor is freed (Android rule).
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.mode == .hosting,
                      self.speakerId != IntercomProtocol.noSpeaker else { return }
                if self.speakerId == IntercomProtocol.hostId {
                    self.stopSpeakingLocally()
                }
                self.log("Talk time limit reached. Floor is free now.")
                self.setSpeakerAsHost(IntercomProtocol.noSpeaker)
            }
            burstDeadline = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
        }
        refreshMembers()
    }

    private func refreshMembers() {
        var list = [Member(id: 0, name: cachedName)]
        let joined = hostClients.values
            .filter { $0.id >= 0 }
            .sorted { $0.id < $1.id }
        for client in joined {
            list.append(Member(id: client.id, name: client.name))
        }
        members = list
    }

    private func broadcastRoster() {
        refreshMembers()
        let body = members.map { "\($0.id):\($0.name)" }.joined(separator: ",")
        broadcastControl(IntercomProtocol.msgRoster + "|" + body)
    }

    private func broadcastControl(_ message: String) {
        sendControl(message, to: nil)
    }

    /// Control notify with retry queue (never silently dropped).
    private func sendControl(_ message: String, to centrals: [CBCentral]?) {
        guard let characteristic = mutableControlChar else { return }
        let data = IntercomProtocol.encodeControl(message)
        let targets = centrals ?? hostClients.values
            .filter { $0.subscribedControl }.map { $0.central }
        guard !targets.isEmpty else { return }
        if let smallest = targets.map({ $0.maximumUpdateValueLength }).min(),
           smallest > 0, data.count > smallest {
            log("WARNING: A group message (\(data.count) bytes) is larger than this Bluetooth link allows (\(smallest)). Roster may look incomplete.")
        }
        let ok = peripheralManager.updateValue(
            data, for: characteristic, onSubscribedCentrals: targets)
        if !ok {
            pendingControlNotifies.append((data, targets))
        }
    }

    private func flushPendingControlNotifies() {
        guard let characteristic = mutableControlChar else { return }
        while let next = pendingControlNotifies.first {
            let ok = peripheralManager.updateValue(
                next.0, for: characteristic, onSubscribedCentrals: next.1)
            if ok {
                pendingControlNotifies.removeFirst()
            } else {
                break
            }
        }
    }

    /// Audio notify: realtime, drop if the BLE queue is full.
    /// Returns false (and counts the drop) when the queue is full.
    @discardableResult
    private func notifyAudio(_ data: Data, to centrals: [CBCentral]?) -> Bool {
        guard let characteristic = mutableAudioChar else { return false }
        let targets = centrals ?? hostClients.values
            .filter { $0.subscribedAudio }.map { $0.central }
        guard !targets.isEmpty else { return false }
        let ok = peripheralManager.updateValue(
            data, for: characteristic, onSubscribedCentrals: targets)
        if !ok {
            txDropped += 1
            if !txDropLoggedOnce {
                txDropLoggedOnce = true
                log("WARNING: Bluetooth is busy, some voice packets are dropping. Move closer together.")
            }
        }
        return ok
    }
}
