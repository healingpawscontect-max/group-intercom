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
    /// Called with 8 kHz mono PCM chunks of `samplesPerPacket` samples
    /// while the mic is on. Called on an audio thread.
    var onMicChunk: (([Int16]) -> Void)?
    /// Called on the main queue when the effective route changes.
    var onRouteChanged: ((AudioRouteKind) -> Void)?
    /// Plain-English events for the STATUS card. Main queue.
    var onLog: ((String) -> Void)?

    /// PCM samples per emitted mic chunk (set from negotiated BLE MTU).
    var samplesPerPacket: Int = IntercomProtocol.frameSamples

    private(set) var routeMode: AudioRouteMode = .auto
    private(set) var currentRoute: AudioRouteKind = .phone
    private(set) var micOn = false

    private let session = AVAudioSession.sharedInstance()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(IntercomProtocol.sampleRate),
        channels: 1, interleaved: false)!
    private let micFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: Double(IntercomProtocol.sampleRate),
        channels: 1, interleaved: true)!

    private var engineRunning = false
    private var tapInstalled = false
    private var micSamples: [Int16] = []
    private let micLock = NSLock()
    private var scheduledBuffers = 0
    private let playLock = NSLock()

    // Adaptive jitter buffer (v1.5, same policy as Android): start
    // 3 frames (120 ms), shrink to 2 (80 ms) while the link is clean,
    // grow to 8 (320 ms) only while packets arrive late or drop.
    // Realtime first: a fixed large buffer stops chopping but makes
    // every reply feel delayed. All fields guarded by playLock.
    private var pendingPcm: [[Int16]] = []
    private var burstActive = false
    private var prebuffering = true
    private var jitterTargetFrames = IntercomProtocol.jitterStartFrames
    private var lastUnderrunAt = Date.distantPast
    private var lastShrinkAt = Date.distantPast
    private var flushWorkItem: DispatchWorkItem?
    private(set) var underrunCount = 0
    private(set) var playDroppedCount = 0

    /// Current adaptive buffer target in ms, for STATUS.
    var jitterTargetMs: Int {
        playLock.lock()
        defer { playLock.unlock() }
        return jitterTargetFrames * IntercomProtocol.frameMs
    }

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
            try? session.setPreferredSampleRate(Double(IntercomProtocol.sampleRate))
            try? session.setPreferredIOBufferDuration(0.01)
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
        pendingPcm = []
        burstActive = false
        prebuffering = true
        flushWorkItem?.cancel()
        flushWorkItem = nil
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
            let ratio = Double(IntercomProtocol.sampleRate) / hwFormat.sampleRate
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

    // MARK: - Playback (adaptive jitter buffer, v1.5)

    /// A remote speaker started (talk-start packet / SPEAKER grant).
    func notifyBurstStart() {
        playLock.lock()
        burstActive = true
        if pendingPcm.isEmpty && scheduledBuffers == 0 {
            prebuffering = true
        }
        playLock.unlock()
    }

    /// Floor freed: drain what is queued, do not count an underrun.
    func notifyBurstEnd() {
        playLock.lock()
        burstActive = false
        playLock.unlock()
        flushPending()
    }

    /// Packets were lost on the link: grow the buffer one frame.
    func notePacketLoss() {
        playLock.lock()
        lastUnderrunAt = Date()
        if jitterTargetFrames < IntercomProtocol.jitterMaxFrames {
            jitterTargetFrames += 1
        }
        playLock.unlock()
    }

    func resetAudioStats() {
        playLock.lock()
        underrunCount = 0
        playDroppedCount = 0
        jitterTargetFrames = IntercomProtocol.jitterStartFrames
        lastUnderrunAt = .distantPast
        lastShrinkAt = .distantPast
        burstActive = false
        prebuffering = true
        pendingPcm = []
        playLock.unlock()
    }

    /// Queue one decoded PCM chunk for playback. While prebuffering,
    /// chunks wait until the adaptive target is reached (or a short
    /// burst flush deadline passes) so one late packet cannot chop
    /// the voice; after that they schedule immediately. Hard cap
    /// 12 frames (480 ms) with drop-oldest so delay never builds up.
    /// Returns true if a queued frame had to be dropped.
    @discardableResult
    func play(pcm: [Int16]) -> Bool {
        guard !pcm.isEmpty else { return false }
        startEngineIfNeeded()
        var dropped = false
        var shouldFlush = false
        var armFlushTimer = false
        playLock.lock()
        // Clean link for a while: shrink toward the realtime minimum.
        let now = Date()
        if jitterTargetFrames > IntercomProtocol.jitterMinFrames,
           now.timeIntervalSince(lastUnderrunAt) > 10,
           now.timeIntervalSince(lastShrinkAt) > 10 {
            jitterTargetFrames -= 1
            lastShrinkAt = now
        }
        pendingPcm.append(pcm)
        while pendingPcm.count + scheduledBuffers > 12 {
            if !pendingPcm.isEmpty {
                pendingPcm.removeFirst()
                playDroppedCount += 1
                dropped = true
            } else {
                break
            }
        }
        if prebuffering {
            if pendingPcm.count >= jitterTargetFrames {
                shouldFlush = true
            } else if pendingPcm.count == 1 {
                armFlushTimer = true
            }
        } else {
            shouldFlush = true
        }
        let flushDelay = Double(jitterTargetFrames + 1)
            * Double(IntercomProtocol.frameMs) / 1000.0
        playLock.unlock()

        if armFlushTimer {
            // Short burst ("ok") must not wait forever for a target it
            // will never reach: flush at target + one frame.
            let work = DispatchWorkItem { [weak self] in
                self?.flushPending()
            }
            playLock.lock()
            flushWorkItem?.cancel()
            flushWorkItem = work
            playLock.unlock()
            DispatchQueue.main.asyncAfter(
                deadline: .now() + flushDelay, execute: work)
        }
        if shouldFlush {
            flushPending()
        }
        return dropped
    }

    private func flushPending() {
        playLock.lock()
        let chunks = pendingPcm
        pendingPcm = []
        if !chunks.isEmpty {
            prebuffering = false
            flushWorkItem?.cancel()
            flushWorkItem = nil
        }
        playLock.unlock()
        for chunk in chunks {
            schedule(chunk)
        }
    }

    private func schedule(_ pcm: [Int16]) {
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: playFormat,
            frameCapacity: AVAudioFrameCount(pcm.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(pcm.count)
        if let channel = buffer.floatChannelData {
            for i in 0..<pcm.count {
                channel[0][i] = Float(pcm[i]) / 32768.0
            }
        }
        playLock.lock()
        scheduledBuffers += 1
        playLock.unlock()
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) {
            [weak self] _ in
            self?.bufferPlayedBack()
        }
        if !player.isPlaying {
            player.play()
        }
    }

    private func bufferPlayedBack() {
        playLock.lock()
        scheduledBuffers = max(0, scheduledBuffers - 1)
        let drained = scheduledBuffers == 0 && pendingPcm.isEmpty
        playLock.unlock()
        guard drained else { return }
        // 60 ms grace (same as Android's poll): the next frame is due
        // every 40 ms, so only a real gap counts as an underrun.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.checkUnderrun()
        }
    }

    private func checkUnderrun() {
        playLock.lock()
        if scheduledBuffers == 0 && pendingPcm.isEmpty {
            if burstActive {
                // Speaker still talking but nothing left to play: a
                // real underrun. Grow the buffer and re-prebuffer so
                // the next late packet does not chop the voice.
                underrunCount += 1
                lastUnderrunAt = Date()
                if jitterTargetFrames < IntercomProtocol.jitterMaxFrames {
                    jitterTargetFrames = min(
                        IntercomProtocol.jitterMaxFrames,
                        jitterTargetFrames + 2)
                }
            }
            prebuffering = true
        }
        playLock.unlock()
    }

    private func log(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onLog?(message)
        }
    }
}
