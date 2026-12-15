import CoreBluetooth
import Foundation
import SwiftUI
import UIKit

struct Member: Identifiable, Equatable {
    let id: Int
    var name: String
}

struct FoundGroup: Identifiable {
    let id: UUID          // peripheral identifier
    var name: String      // host display name
    let peripheral: CBPeripheral
}

enum GroupMode: Equatable {
    case idle
    case scanning
    case hosting
    case joining
    case client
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

    // Host side
    private var mutableAudioChar: CBMutableCharacteristic?
    private var mutableControlChar: CBMutableCharacteristic?
    private struct HostClient {
        var central: CBCentral
        var id: Int = -1
        var name: String = ""
        var subscribedAudio = false
        var subscribedControl = false
    }
    private var hostClients: [UUID: HostClient] = [:]
    private var pendingControlNotifies: [(Data, [CBCentral]?)] = []
    private var burstDeadline: DispatchWorkItem?
    private var serviceAdded = false
    private var wantAdvertise = false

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
            DispatchQueue.main.async { self?.sendMicChunk(samples) }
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
        lines.append("• Audio route now: \(audio.detectRoute().label) (\(audio.routeMode.label))")
        lines.append(audio.outputVolumePercent > 0
            ? "✓ Volume \(audio.outputVolumePercent)%"
            : "✗ Volume is 0% — turn it up")
        lines.append("• \(UIDevice.current.name), iOS \(UIDevice.current.systemVersion), app Version 1.2")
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
        guard mode == .idle || mode == .scanning else { return }
        stopScan()
        guard peripheralManager.state == .poweredOn else {
            log("ERROR: Bluetooth is \(stateText(peripheralManager.state)). Turn Bluetooth on, then tap Create Group again.")
            return
        }
        audio.requestMicPermission { [weak self] granted in
            guard let self = self else { return }
            if !granted {
                self.log("ERROR: Microphone permission denied. Enable it in Settings > Group Intercom.")
            }
            self.startHosting()
        }
    }

    private func startHosting() {
        mode = .hosting
        myId = IntercomProtocol.hostId
        speakerId = IntercomProtocol.noSpeaker
        members = [Member(id: 0, name: cachedName)]
        hostClients = [:]
        pendingControlNotifies = []
        audio.activateSession()
        updatePacketSize()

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
            log("Creating group…")
        } else {
            startAdvertising()
        }
    }

    private func startAdvertising() {
        // iOS allows only local name + service UUIDs in advertising.
        // Android's scanner falls back to the device/local name, and the
        // real host name also arrives in WELCOME/ROSTER.
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [serviceUUID],
            CBAdvertisementDataLocalNameKey: cachedName
        ])
    }

    // MARK: - Join group (client)

    func joinGroupTapped() {
        guard mode == .idle else { return }
        guard centralManager.state == .poweredOn else {
            log("ERROR: Bluetooth is \(stateText(centralManager.state)). Turn Bluetooth on, then tap Join Group again.")
            return
        }
        audio.requestMicPermission { [weak self] granted in
            guard let self = self else { return }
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
        myId = -1
        speakerId = IntercomProtocol.noSpeaker
        members = []
        let peripheral = group.peripheral
        hostPeripheral = peripheral
        peripheral.delegate = self
        audio.activateSession()
        log("Connecting to \(group.name)'s group…")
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
        stopSpeakingLocally()
        pttHeld = false
        floorRequested = false
        helloTimer?.invalidate()
        helloTimer = nil
        joinDeadline?.cancel()
        stopScan()

        if mode == .client || mode == .joining {
            if let peripheral = hostPeripheral {
                if mode == .client {
                    sendControlToHost(IntercomProtocol.msgBye)
                }
                centralManager.cancelPeripheralConnection(peripheral)
            }
        }
        if mode == .hosting {
            peripheralManager.stopAdvertising()
            // Tell clients the group ended (best effort), then drop service.
            broadcastControl(IntercomProtocol.msgSpeaker + "|-1")
            peripheralManager.removeAllServices()
            serviceAdded = false
            mutableAudioChar = nil
            mutableControlChar = nil
            hostClients = [:]
            burstDeadline?.cancel()
        }
        hostPeripheral = nil
        audioCharacteristic = nil
        controlCharacteristic = nil
        welcomed = false
        mode = .idle
        myId = -1
        speakerId = IntercomProtocol.noSpeaker
        members = []
        foundGroups = []
        audio.deactivateSession()
        if !silent {
            log("You left the group.")
        }
    }

    // MARK: - Push to talk

    func pttPressed() {
        guard !pttHeld else { return }
        pttHeld = true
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
            } else {
                log("Someone else is talking. Wait for them to finish.")
            }
        }
    }

    func pttReleased() {
        guard pttHeld else { return }
        pttHeld = false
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
            } else if floorRequested {
                floorRequested = false
                sendControlToHost(IntercomProtocol.msgFloorRel)
            }
        default:
            break
        }
    }

    private func startSpeakingLocally() {
        guard !iAmSpeaking else { return }
        encoder.reset()
        firstPacketOfBurst = true
        audio.startMic()
        iAmSpeaking = true
        if members.count <= 1 {
            log("You are talking, but nobody else has joined yet.")
        } else {
            log("You are talking — the group can hear you.")
        }
    }

    private func stopSpeakingLocally() {
        if iAmSpeaking {
            audio.stopMic()
            iAmSpeaking = false
        }
    }

    // MARK: - Audio packet send/receive

    private func updatePacketSize() {
        var mtu = 247
        if mode == .client || mode == .joining, let peripheral = hostPeripheral {
            let maxWrite = peripheral.maximumWriteValueLength(for: .withoutResponse)
            if maxWrite > 0 { mtu = maxWrite + 3 }
        } else if mode == .hosting {
            let lengths = hostClients.values.map { $0.central.maximumUpdateValueLength }
            if let smallest = lengths.min(), smallest > 0 {
                mtu = smallest + 3
            }
        }
        audio.samplesPerPacket = IntercomProtocol.samplesPerPacket(mtu: mtu)
    }

    private func sendMicChunk(_ samples: [Int16]) {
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
            notifyAudio(packet, to: nil) // all subscribed clients
        } else if mode == .client,
                  let peripheral = hostPeripheral,
                  let characteristic = audioCharacteristic {
            if peripheral.canSendWriteWithoutResponse {
                peripheral.writeValue(packet, for: characteristic, type: .withoutResponse)
            }
            // else: drop this packet; next one decodes independently.
        }
    }

    private func handleIncomingAudio(_ data: Data) {
        guard let header = IntercomProtocol.parseAudioPacket(data) else { return }
        if header.senderId == myId { return }
        if !header.talkStart, let last = lastRxSeq[header.senderId],
           !IntercomProtocol.seqNewer(header.seq, than: last) {
            return // duplicate / out of order
        }
        lastRxSeq[header.senderId] = header.seq
        decoder.setState(predictor: header.predictor, index: header.index)
        let pcm = decoder.decodeBlock(header.payload)
        audio.play(pcm: pcm)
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
        if foundGroups.contains(where: { $0.id == peripheral.identifier }) { return }

        var hostName: String? = nil
        if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            hostName = IntercomProtocol.hostName(fromManufacturerData: mfg)
        }
        if hostName == nil,
           let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
           !local.isEmpty {
            hostName = IntercomProtocol.sanitizeName(local)
        }
        if hostName == nil, let pname = peripheral.name, !pname.isEmpty {
            hostName = IntercomProtocol.sanitizeName(pname)
        }
        let displayName = hostName ?? "Nearby"
        foundGroups.append(FoundGroup(
            id: peripheral.identifier, name: displayName, peripheral: peripheral))
        log("Group found ✓ Tap 'Join \(displayName)'s group' to join.")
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
        log("Group services found ✓ Saying hello to the host…")
        updatePacketSize()
        startHelloRetries()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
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
        sendControlToHost(IntercomProtocol.msgHello + "|" + cachedName)
    }

    func sendControlToHost(_ message: String) {
        guard let peripheral = hostPeripheral,
              let characteristic = controlCharacteristic else { return }
        peripheral.writeValue(
            IntercomProtocol.encodeControl(message),
            for: characteristic, type: .withResponse)
    }

    private func handleControlFromHost(_ message: String) {
        let parts = message.split(separator: "|", omittingEmptySubsequences: false)
            .map(String.init)
        guard let cmd = parts.first else { return }
        switch cmd {
        case IntercomProtocol.msgWelcome:
            guard parts.count > 1, let id = Int(parts[1]) else {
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
            log("You joined the group ✓ (host: \(hostName))")
        case IntercomProtocol.msgRoster:
            guard parts.count > 1 else { return }
            var parsed: [Member] = []
            for entry in parts[1].split(separator: ",") {
                let pair = entry.split(separator: ":", maxSplits: 1).map(String.init)
                if pair.count == 2, let id = Int(pair[0]) {
                    parsed.append(Member(id: id, name: pair[1]))
                }
            }
            if !parsed.isEmpty { members = parsed }
        case IntercomProtocol.msgSpeaker:
            guard parts.count > 1, let id = Int(parts[1]) else { return }
            speakerId = id
            if id == myId {
                if pttHeld {
                    floorRequested = false
                    startSpeakingLocally()
                }
            } else {
                if iAmSpeaking { stopSpeakingLocally() }
                if id == IntercomProtocol.noSpeaker {
                    log("Nobody is talking. Hold the button to talk.")
                } else if let member = members.first(where: { $0.id == id }) {
                    log("\(member.name) is talking…")
                }
            }
        case IntercomProtocol.msgDenied:
            floorRequested = false
            log("Someone else is talking. Wait for them to finish.")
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
            log("Group created ✓ Now tap Join Group on the other phones.")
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
        hostClients[central.identifier] = client
        updatePacketSize()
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

        switch cmd {
        case IntercomProtocol.msgHello:
            let name = IntercomProtocol.sanitizeName(parts.count > 1 ? parts[1] : nil)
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
            sendControl(IntercomProtocol.msgWelcome + "|\(client.id)|" + cachedName,
                        to: [central])
            broadcastRoster()
            broadcastControl(IntercomProtocol.msgSpeaker + "|\(speakerId)")
            updatePacketSize()

        case IntercomProtocol.msgFloorReq:
            guard client.id >= 0 else { return } // HELLO first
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
            if client.id >= 0, speakerId == client.id {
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
              let client = hostClients[central.identifier],
              client.id >= 0,
              speakerId == client.id,
              let header = IntercomProtocol.parseAudioPacket(data),
              header.senderId == client.id else { return }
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
        speakerId = id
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
    private func notifyAudio(_ data: Data, to centrals: [CBCentral]?) {
        guard let characteristic = mutableAudioChar else { return }
        let targets = centrals ?? hostClients.values
            .filter { $0.subscribedAudio }.map { $0.central }
        guard !targets.isEmpty else { return }
        _ = peripheralManager.updateValue(
            data, for: characteristic, onSubscribedCentrals: targets)
    }
}
