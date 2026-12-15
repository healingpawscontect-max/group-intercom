import AVFoundation
import Foundation

enum AudioRouteKind: Equatable {
    case earbuds   // Bluetooth headset/earbuds (HFP or LE Audio)
    case wired     // Wired headset / headphones
    case phone     // Phone mic + loudspeaker

    var label: String {
        switch self {
        case .earbuds: return "🎧 Earbuds"
        case .wired: return "🎧 Wired headset"
        case .phone: return "📱 Phone speaker"
        }
    }
}

enum AudioRouteMode: Equatable {
    case auto
    case phoneSpeaker
    case earbuds

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .phoneSpeaker: return "Phone"
        case .earbuds: return "Earbuds"
        }
    }
}

/// Microphone capture, voice playback and earbuds/phone audio routing.
///
/// Routing rule (same as Android v3): if earbuds/headset are connected,
/// mic + speaker use them; otherwise the phone mic + loudspeaker.
/// iOS does most of this itself with `.playAndRecord` + `.voiceChat` +
/// `.allowBluetooth` + `.defaultToSpeaker`: a connected Bluetooth headset
/// becomes the route, and with no headset the loudspeaker is used.
/// We watch route-change notifications to update the UI pill live and
/// allow a manual override (force speaker / back to system route).
final class AudioIO {
    /// Called with 16 kHz mono PCM chunks of `samplesPerPacket` samples
    /// while the mic is on. Called on an audio thread.
    var onMicChunk: (([Int16]) -> Void)?
    /// Called on the main queue when the effective route changes.
    var onRouteChanged: ((AudioRouteKind) -> Void)?
    /// Plain-English events for the STATUS card. Main queue.
    var onLog: ((String) -> Void)?

    /// PCM samples per emitted mic chunk (set from negotiated BLE MTU).
    var samplesPerPacket: Int = 480

    private(set) var routeMode: AudioRouteMode = .auto
    private(set) var currentRoute: AudioRouteKind = .phone
    private(set) var micOn = false

    private let session = AVAudioSession.sharedInstance()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000,
        channels: 1, interleaved: false)!
    private let micFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000,
        channels: 1, interleaved: true)!

    private var engineRunning = false
    private var tapInstalled = false
    private var micSamples: [Int16] = []
    private let micLock = NSLock()
    private var scheduledBuffers = 0
    private let playLock = NSLock()

    init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(routeChanged(_:)),
            name: AVAudioSession.routeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(interruption(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
        currentRoute = detectRoute()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Session

    /// Configure + activate the voice session. Call when entering a group
    /// (create/join) so idle music/earbuds are never hijacked.
    func activateSession() {
        do {
            try session.setCategory(
                .playAndRecord, mode: .voiceChat,
                options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker])
            try? session.setPreferredSampleRate(16000)
            try? session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
            applyRouteMode()
            refreshRoute(announce: true)
        } catch {
            log("ERROR: Audio session failed: \(error.localizedDescription)")
        }
    }

    func deactivateSession() {
        stopMic()
        player.stop()
        // Reset the jitter counter: player.stop() may never fire the
        // scheduled-buffer completions, and v1.2 then dropped ALL
        // incoming audio in every later session (silent forever).
        playLock.lock()
        scheduledBuffers = 0
        playLock.unlock()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engineRunning {
            engine.stop()
            engineRunning = false
        }
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    var micPermissionGranted: Bool {
        session.recordPermission == .granted
    }

    func requestMicPermission(_ done: @escaping (Bool) -> Void) {
        if micPermissionGranted {
            done(true)
            return
        }
        session.requestRecordPermission { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    var outputVolumePercent: Int {
        Int((session.outputVolume * 100).rounded())
    }

    // MARK: - Routing

    var earbudsDetected: Bool {
        let inputs = session.availableInputs ?? []
        if inputs.contains(where: {
            $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE
        }) {
            return true
        }
        return session.currentRoute.outputs.contains {
            $0.portType == .bluetoothHFP
                || $0.portType == .bluetoothA2DP
                || $0.portType == .bluetoothLE
        }
    }

    func detectRoute() -> AudioRouteKind {
        for output in session.currentRoute.outputs {
            switch output.portType {
            case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE:
                return .earbuds
            case .headphones, .headsetMic, .usbAudio:
                return .wired
            default:
                continue
            }
        }
        return .phone
    }

    /// Cycle Auto -> Phone speaker -> Earbuds (if present) -> Auto.
    func cycleRouteMode() {
        switch routeMode {
        case .auto:
            routeMode = .phoneSpeaker
        case .phoneSpeaker:
            routeMode = earbudsDetected ? .earbuds : .auto
        case .earbuds:
            routeMode = .auto
        }
        applyRouteMode()
        refreshRoute(announce: true)
    }

    private func applyRouteMode() {
        do {
            switch routeMode {
            case .phoneSpeaker:
                try session.overrideOutputAudioPort(.speaker)
            case .auto, .earbuds:
                // System route: Bluetooth headset if connected,
                // otherwise loudspeaker (thanks to .defaultToSpeaker).
                try session.overrideOutputAudioPort(.none)
            }
        } catch {
            log("Audio route change failed: \(error.localizedDescription)")
        }
    }

    private func refreshRoute(announce: Bool) {
        let route = detectRoute()
        let changed = route != currentRoute
        currentRoute = route
        if changed || announce {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.onRouteChanged?(self.currentRoute)
            }
        }
        if changed {
            switch route {
            case .earbuds:
                log("Audio: Bluetooth earbuds ✓ (mic + speaker on earbuds)")
            case .wired:
                log("Audio: Wired headset ✓")
            case .phone:
                log("Audio: Phone speaker (phone mic + loudspeaker)")
            }
        }
    }

    @objc private func routeChanged(_ note: Notification) {
        // Input format may have changed (e.g. earbuds mic 16 kHz);
        // reinstall the tap so conversion uses the new hardware format.
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
            if micOn { installTap() }
        }
        refreshRoute(announce: true)
    }

    @objc private func interruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            log("Audio interrupted (call or other app).")
        } else if type == .ended {
            try? session.setActive(true)
            startEngineIfNeeded()
            log("Audio resumed.")
        }
    }

    // MARK: - Engine

    private func startEngineIfNeeded() {
        if !engine.isRunning {
            engineRunning = false
            if player.engine == nil {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: playFormat)
            }
            engine.prepare()
            do {
                try engine.start()
                engineRunning = true
            } catch {
                engineRunning = false
                log("ERROR: Audio engine failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Microphone

    /// Returns false if the mic truly did not start (no input, converter
    /// failure, engine failure) so the UI never claims "the group can
    /// hear you" over a dead microphone (v1.2 false positive).
    @discardableResult
    func startMic() -> Bool {
        activateSession()
        startEngineIfNeeded()
        guard engine.isRunning else { return false }
        micLock.lock()
        micSamples.removeAll()
        micLock.unlock()
        if !tapInstalled { installTap() }
        guard tapInstalled else { return false }
        micOn = true
        return true
    }

    func stopMic() {
        micOn = false
        micLock.lock()
        micSamples.removeAll()
        micLock.unlock()
    }

    private func installTap() {
        let input = engine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            log("ERROR: No microphone input available.")
            return
        }
        guard let converter = AVAudioConverter(from: hwFormat, to: micFormat) else {
            log("ERROR: Microphone format not supported.")
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) {
            [weak self] buffer, _ in
            guard let self = self, self.micOn else { return }
            let ratio = 16000.0 / hwFormat.sampleRate
            let capacity = AVAudioFrameCount(
                Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(
                pcmFormat: self.micFormat, frameCapacity: capacity) else { return }
            var fed = false
            var convError: NSError?
            let status = converter.convert(to: out, error: &convError) { _, outStatus in
                if fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, let channel = out.int16ChannelData else { return }
            let count = Int(out.frameLength)
            guard count > 0 else { return }
            let samples = Array(UnsafeBufferPointer(start: channel[0], count: count))
            self.micLock.lock()
            self.micSamples.append(contentsOf: samples)
            var chunks: [[Int16]] = []
            while self.micSamples.count >= self.samplesPerPacket {
                chunks.append(Array(self.micSamples.prefix(self.samplesPerPacket)))
                self.micSamples.removeFirst(self.samplesPerPacket)
            }
            self.micLock.unlock()
            for chunk in chunks {
                self.onMicChunk?(chunk)
            }
        }
        tapInstalled = true
    }

    // MARK: - Playback

    /// Queue one decoded PCM chunk for playback. Jitter handling: if we
    /// fall more than ~25 chunks behind, drop new audio to stay live
    /// (same policy as Android's playback queue).
    func play(pcm: [Int16]) {
        guard !pcm.isEmpty else { return }
        startEngineIfNeeded()
        playLock.lock()
        if scheduledBuffers > 25 {
            playLock.unlock()
            return
        }
        scheduledBuffers += 1
        playLock.unlock()

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: playFormat,
            frameCapacity: AVAudioFrameCount(pcm.count)) else {
            decrementScheduled()
            return
        }
        buffer.frameLength = AVAudioFrameCount(pcm.count)
        if let channel = buffer.floatChannelData {
            for i in 0..<pcm.count {
                channel[0][i] = Float(pcm[i]) / 32768.0
            }
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) {
            [weak self] _ in
            self?.decrementScheduled()
        }
        if !player.isPlaying {
            player.play()
        }
    }

    private func decrementScheduled() {
        playLock.lock()
        scheduledBuffers = max(0, scheduledBuffers - 1)
        playLock.unlock()
    }

    private func log(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onLog?(message)
        }
    }
}
