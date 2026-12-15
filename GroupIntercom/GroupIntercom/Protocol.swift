import Foundation

/// Wire protocol shared with the Android app — identical UUIDs, packet
/// framing and control messages. Full spec: ../../README.md (Android).
///
/// BLE GATT layout:
///   Service  7c9e0001-3f4a-4b1c-9d2e-5a6b7c8d9e0f
///   AUDIO    7c9e0002-3f4a-4b1c-9d2e-5a6b7c8d9e0f  (write-no-response + notify)
///   CONTROL  7c9e0003-3f4a-4b1c-9d2e-5a6b7c8d9e0f  (write + notify)
///
/// One phone is HOST (advertiser + GATT server, member id 0). Others are
/// CLIENTS (scan + connect, ids 1..5 assigned by host). Push-to-talk with
/// host-arbitrated floor control: only one speaker at a time.
enum IntercomProtocol {
    static let serviceUUIDString = "7c9e0001-3f4a-4b1c-9d2e-5a6b7c8d9e0f"
    static let audioUUIDString = "7c9e0002-3f4a-4b1c-9d2e-5a6b7c8d9e0f"
    static let controlUUIDString = "7c9e0003-3f4a-4b1c-9d2e-5a6b7c8d9e0f"

    /// App version carried in HELLO/WELCOME (v1.5+). Peers on another
    /// version decode audio at the wrong rate, so a mismatch must be
    /// warned about loudly instead of sounding broken.
    static let appVersion = "1.6"

    // v1.5 audio: 8 kHz IMA ADPCM = 32 kbps in 40 ms frames.
    // v1.4 used 16 kHz/64 kbps with MTU-sized frames: at iPhone MTU 185
    // that was ~46 packets/sec, more than a 30 ms BLE connection event
    // can carry one notification at a time (~33/sec), so ~27% of the
    // voice dropped and chopped on BOTH directions even side by side.
    // 40 ms frames = 25 packets/sec (75% of that capacity, real
    // headroom); a 30 ms frame would be 33/sec = 100% with zero
    // headroom, and 20 ms would be 50/sec. See test/audio_simulation.py.
    static let sampleRate = 8000
    static let frameSamples = 320   // 40 ms at 8 kHz
    static let frameMs = 40
    // Adaptive jitter buffer (frames): start 3 (120 ms), shrink to 2
    // (80 ms) when the link is clean, grow to 8 (320 ms) only while
    // packets arrive late or drop. Realtime first, smoothness second.
    static let jitterMinFrames = 2
    static let jitterStartFrames = 3
    static let jitterMaxFrames = 8
    static let hostId = 0
    static let noSpeaker = -1
    static let maxMembers = 6

    // MARK: - Audio packet framing
    // [0]    sender id (0 = host, 1.. = clients)
    // [1..2] sequence number, uint16 big-endian, wraps
    // [3]    flags: bit0 = first packet of a talk burst
    // [4..5] ADPCM predictor at packet start, int16 big-endian
    // [6]    ADPCM step index at packet start (0..88)
    // [7..]  IMA ADPCM payload, low nibble first, 2 samples per byte
    static let audioHeaderSize = 7
    static let flagTalkStart: UInt8 = 0x01

    /// Max ADPCM payload bytes that fit one ATT value at this MTU.
    static func maxAudioPayload(mtu: Int) -> Int {
        let v = mtu - 3 - audioHeaderSize
        return v < 8 ? 8 : v
    }

    /// PCM samples per packet at this MTU: one 40 ms frame (320
    /// samples, 167-byte packet) whenever it fits, smaller frames on a
    /// small-MTU link. (Same formula as Android.) The packet must
    /// never exceed mtu-3 bytes: at MTU 23 that is 20 bytes = 7 header
    /// + 13 payload = 26 samples. A 23-byte MTU cannot carry realtime
    /// voice at any frame size; there the sender drops oldest and the
    /// receiver conceals gaps, so some voice still gets through
    /// instead of silence, and STATUS shows the MTU.
    static func samplesPerPacket(mtu: Int) -> Int {
        var samples = maxAudioPayload(mtu: mtu) * 2
        if samples > frameSamples { samples = frameSamples }
        if samples % 2 != 0 { samples -= 1 }
        return samples
    }

    static func buildAudioPacket(senderId: Int, seq: Int, talkStart: Bool,
                                 predictor: Int, index: Int,
                                 adpcm: [UInt8]) -> Data {
        var p = Data(capacity: audioHeaderSize + adpcm.count)
        p.append(UInt8(senderId & 0xFF))
        p.append(UInt8((seq >> 8) & 0xFF))
        p.append(UInt8(seq & 0xFF))
        p.append(talkStart ? flagTalkStart : 0)
        let pred = UInt16(bitPattern: Int16(clamping: predictor))
        p.append(UInt8((pred >> 8) & 0xFF))
        p.append(UInt8(pred & 0xFF))
        p.append(UInt8(index & 0xFF))
        p.append(contentsOf: adpcm)
        return p
    }

    struct AudioHeader {
        let senderId: Int
        let seq: Int
        let talkStart: Bool
        let predictor: Int
        let index: Int
        let payload: [UInt8]
    }

    static func parseAudioPacket(_ data: Data) -> AudioHeader? {
        guard data.count > audioHeaderSize else { return nil }
        let b = [UInt8](data)
        let predictor = Int(Int16(bitPattern: (UInt16(b[4]) << 8) | UInt16(b[5])))
        return AudioHeader(
            senderId: Int(b[0]),
            seq: (Int(b[1]) << 8) | Int(b[2]),
            talkStart: (b[3] & flagTalkStart) != 0,
            predictor: predictor,
            index: Int(b[6]),
            payload: Array(b[audioHeaderSize...])
        )
    }

    /// True if seq `a` is newer than `b` (uint16 wrap aware).
    static func seqNewer(_ a: Int, than b: Int) -> Bool {
        let diff = (a - b) & 0xFFFF
        return diff != 0 && diff < 0x8000
    }

    // MARK: - Control messages (UTF-8 text, "|" separated)
    // Client -> Host:  HELLO|<name>|<appVersion> | FLOOR_REQ | FLOOR_REL | BYE | PING
    // Host -> Clients: WELCOME|<yourId>|<hostName>|<groupCode>|<appVersion>
    //                  ROSTER|<id>:<name>,<id>:<name>,...
    //                  SPEAKER|<id>          (-1 = nobody, 0 = host)
    //                  DENIED                (floor busy)
    //                  PONG                  (heartbeat reply)
    // v1.3: PING/PONG heartbeat (~3 s) proves the link is alive on both
    // sides; silence is declared "connection lost" instead of showing a
    // stale roster. groupCode is a fresh 4-digit code per session shown
    // on host screen, join button and joined screen. Older peers ignore
    // PING/PONG and the extra WELCOME field.
    // v1.5: HELLO/WELCOME carry the app version as a trailing field;
    // a missing/different version means the peer is on another
    // release and both sides warn "install 1.6 on the other phone".
    // v1.6: same 8 kHz audio + floor protocol, adds Call Mode (VAD)
    // and the sage redesign. No wire change, so a 1.5 peer would
    // still decode audio, but the version warning stays loud so
    // both phones move to 1.6 together.
    static let msgHello = "HELLO"
    static let msgFloorReq = "FLOOR_REQ"
    static let msgFloorRel = "FLOOR_REL"
    static let msgBye = "BYE"
    static let msgPing = "PING"
    static let msgWelcome = "WELCOME"
    static let msgRoster = "ROSTER"
    static let msgSpeaker = "SPEAKER"
    static let msgDenied = "DENIED"
    static let msgPong = "PONG"

    /// Heartbeat cadence and the silence that means "connection lost".
    static let heartbeatSeconds: TimeInterval = 3
    static let linkTimeoutSeconds: TimeInterval = 10

    /// True for a 4-digit group session code.
    static func isGroupCode(_ s: String) -> Bool {
        s.count == 4 && s.allSatisfy { $0.isNumber && $0.isASCII }
    }

    /// Parse an advertised host label into (hostName, groupCode).
    /// Android hosts advertise manufacturer data "1234|Name"; iPhone
    /// hosts advertise local name "Name #1234". Plain names return "".
    static func parseAdvertisedHost(_ raw: String) -> (name: String, code: String) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.count > 5 {
            let code = String(s.prefix(4))
            let fifth = s[s.index(s.startIndex, offsetBy: 4)]
            if fifth == "|", isGroupCode(code) {
                return (sanitizeName(String(s.dropFirst(5))), code)
            }
        }
        if let hash = s.lastIndex(of: "#"), hash != s.startIndex {
            let code = String(s[s.index(after: hash)...])
                .trimmingCharacters(in: .whitespaces)
            if isGroupCode(code) {
                return (sanitizeName(String(s[..<hash])), code)
            }
        }
        return (s.isEmpty ? "" : sanitizeName(s), "")
    }

    static func encodeControl(_ msg: String) -> Data {
        Data(msg.utf8)
    }

    static func decodeControl(_ data: Data) -> String {
        (String(data: data, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Names travel inside ROSTER, so strip separators and cap length.
    /// (Same rule as Android: max 16 chars, | : , and control chars removed.)
    static func sanitizeName(_ name: String?) -> String {
        guard let name = name else { return "Member" }
        var out = ""
        for scalar in name.unicodeScalars {
            if out.count >= 16 { break }
            let c = Character(scalar)
            if c == "|" || c == ":" || c == "," { continue }
            if scalar.value < 0x20 { continue }
            out.append(c)
        }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Member" : trimmed
    }

    /// Host name inside Android advertising manufacturer data: company id
    /// 0xFFFF (little-endian on air: FF FF) followed by UTF-8 name bytes,
    /// truncated to 20 bytes. iOS cannot advertise manufacturer data, so
    /// an iPhone host puts its name in the local-name field instead —
    /// Android's scanner already falls back to the device name.
    /// Returns the RAW advertised label ("1234|Name" in v1.3, plain name
    /// before) — feed it to parseAdvertisedHost. Sanitising here would
    /// strip the "|" and destroy the group code.
    static func hostName(fromManufacturerData data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count > 2, bytes[0] == 0xFF, bytes[1] == 0xFF else { return nil }
        let nameBytes = Array(bytes[2...])
        guard let name = String(bytes: nameBytes, encoding: .utf8), !name.isEmpty else {
            return nil
        }
        return name
    }
}

#if DEBUG
/// Tiny self-test, run once at launch in Debug builds. Mirrors the
/// Android host-side test (ADPCM roundtrip + framing + name rules).
enum ProtocolSelfTest {
    static func run() -> String {
        // ADPCM roundtrip on a 440 Hz sine, one packet dropped mid-stream.
        var encoder = Adpcm()
        var decoder = Adpcm()
        let packetSamples = IntercomProtocol.frameSamples
        var totalError = 0.0
        var totalSignal = 0.0
        var phase = 0.0
        for packet in 0..<20 {
            var pcm: [Int16] = []
            for _ in 0..<packetSamples {
                let v = sin(phase) * 12000.0
                pcm.append(Int16(v))
                phase += 2.0 * Double.pi * 440.0 / Double(IntercomProtocol.sampleRate)
            }
            let snapPredictor = encoder.predictor
            let snapIndex = encoder.index
            let encoded = encoder.encodeBlock(pcm)
            if packet == 10 { continue } // dropped packet
            decoder.setState(predictor: snapPredictor, index: snapIndex)
            let decoded = decoder.decodeBlock(encoded)
            for i in 0..<min(pcm.count, decoded.count) {
                let err = Double(pcm[i]) - Double(decoded[i])
                totalError += err * err
                totalSignal += Double(pcm[i]) * Double(pcm[i])
            }
        }
        let snr = totalError > 0 ? 10.0 * log10(totalSignal / totalError) : 99.0

        // Packet framing roundtrip.
        let pkt = IntercomProtocol.buildAudioPacket(
            senderId: 3, seq: 65535, talkStart: true,
            predictor: -1234, index: 42, adpcm: [0x21, 0x43])
        let parsed = IntercomProtocol.parseAudioPacket(pkt)
        let framingOK = parsed?.senderId == 3 && parsed?.seq == 65535
            && parsed?.talkStart == true && parsed?.predictor == -1234
            && parsed?.index == 42 && parsed?.payload == [0x21, 0x43]

        let seqOK = IntercomProtocol.seqNewer(0, than: 65535)
            && !IntercomProtocol.seqNewer(65535, than: 0)
        let nameOK = IntercomProtocol.sanitizeName("Ta|l:ha,") == "Talha"
            && IntercomProtocol.sanitizeName("") == "Member"

        let ok = snr > 25.0 && framingOK && seqOK && nameOK
        return "Self-test \(ok ? "PASS" : "FAIL") (ADPCM SNR \(String(format: "%.1f", snr)) dB)"
    }
}
#endif
