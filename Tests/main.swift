import Foundation

// Standalone protocol tests, compiled and run on the GitHub macOS runner
// before the app build (see .github/workflows/build-ios.yml):
//   swiftc -D DEBUG -o /tmp/protocol-tests \
//     GroupIntercom/GroupIntercom/Protocol.swift \
//     GroupIntercom/GroupIntercom/Adpcm.swift Tests/main.swift
// Mirrors the Android host-side TestMain checks for the shared protocol.

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "PASS " : "FAIL ") + name + (detail.isEmpty ? "" : " " + detail))
    if !ok { failures += 1 }
}

// Packet fits every MTU, same numbers as Android.
for mtu in [23, 100, 185, 247, 512] {
    let samples = IntercomProtocol.samplesPerPacket(mtu: mtu)
    let packetBytes = IntercomProtocol.audioHeaderSize + samples / 2
    check("packet fits MTU \(mtu)", packetBytes <= mtu - 3,
          "packet=\(packetBytes)B att=\(mtu - 3)B samples=\(samples)")
}
check("samplesPerPacket(23)==26", IntercomProtocol.samplesPerPacket(mtu: 23) == 26)
check("samplesPerPacket(185)==320", IntercomProtocol.samplesPerPacket(mtu: 185) == 320)
check("samplesPerPacket(247)==320", IntercomProtocol.samplesPerPacket(mtu: 247) == 320)
check("v1.6 audio constants (same as 1.5)", IntercomProtocol.sampleRate == 8000
      && IntercomProtocol.frameSamples == 320
      && IntercomProtocol.frameMs == 40
      && IntercomProtocol.jitterMinFrames == 2
      && IntercomProtocol.jitterStartFrames == 3
      && IntercomProtocol.jitterMaxFrames == 8
      && IntercomProtocol.appVersion == "1.6")

// Header roundtrip incl. sequence wrap.
let pkt = IntercomProtocol.buildAudioPacket(
    senderId: 1, seq: 65535, talkStart: true, predictor: -1234, index: 42,
    adpcm: [0x21, 0x43])
let parsed = IntercomProtocol.parseAudioPacket(pkt)
check("header roundtrip", parsed?.senderId == 1 && parsed?.seq == 65535
      && parsed?.talkStart == true && parsed?.predictor == -1234
      && parsed?.index == 42 && parsed?.payload == [0x21, 0x43])

// ADPCM roundtrip at minimum-MTU frame size (26 samples).
var encoder = Adpcm()
var meanErr = 0.0
var count = 0
for frame in 0..<40 {
    var pcm: [Int16] = []
    for i in 0..<26 {
        let t = Double(frame * 26 + i)
        pcm.append(Int16(9000.0 * sin(2.0 * Double.pi * 330.0 * t / 8000.0)))
    }
    let pred = encoder.predictor
    let idx = encoder.index
    let encoded = encoder.encodeBlock(pcm)
    var decoder = Adpcm()
    decoder.setState(predictor: pred, index: idx)
    let decoded = decoder.decodeBlock(encoded)
    if frame > 0 {
        for i in 0..<min(pcm.count, decoded.count) {
            meanErr += Double(abs(Int(pcm[i]) - Int(decoded[i])))
            count += 1
        }
    }
}
check("MTU23-frame audio roundtrip close", count > 0 && meanErr / Double(count) < 600,
      "meanAbsErr=\(count > 0 ? meanErr / Double(count) : -1)")

// Group code + advertised label parsing (both host kinds).
check("group code valid", IntercomProtocol.isGroupCode("4821")
      && !IntercomProtocol.isGroupCode("482")
      && !IntercomProtocol.isGroupCode("48a1"))
let a = IntercomProtocol.parseAdvertisedHost("4821|Android")
check("parse Android label", a.name == "Android" && a.code == "4821", "\(a.name)/\(a.code)")
let b = IntercomProtocol.parseAdvertisedHost("iPhone #9073")
check("parse iPhone label", b.name == "iPhone" && b.code == "9073", "\(b.name)/\(b.code)")
let c = IntercomProtocol.parseAdvertisedHost("Member")
check("parse old label no code", c.name == "Member" && c.code.isEmpty)
check("sanitize strips separators",
      IntercomProtocol.sanitizeName("Ali|:, Raza") == "Ali Raza")
check("sanitize empty fallback", IntercomProtocol.sanitizeName("") == "Member")
check("heartbeat constants", IntercomProtocol.heartbeatSeconds == 3
      && IntercomProtocol.linkTimeoutSeconds == 10
      && IntercomProtocol.msgPing == "PING"
      && IntercomProtocol.msgPong == "PONG")
check("seq wrap", IntercomProtocol.seqNewer(0, than: 65535)
      && !IntercomProtocol.seqNewer(65535, than: 0)
      && !IntercomProtocol.seqNewer(42, than: 42))

#if DEBUG
let selfTest = ProtocolSelfTest.run()
check("built-in self-test", selfTest.contains("PASS"), selfTest)
#endif

print(failures == 0 ? "ALL SWIFT PROTOCOL TESTS PASSED" : "\(failures) SWIFT TEST(S) FAILED")
exit(failures == 0 ? 0 : 1)
