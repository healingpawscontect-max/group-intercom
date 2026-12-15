import Foundation

/// IMA ADPCM codec — exact port of Android `Adpcm.java` (same tables,
/// same math), so iPhone and Android audio packets decode identically.
///
/// 8 kHz mono PCM16 -> 4 bits/sample (32 kbps, v1.5). Encoder/decoder state
/// (predictor + step index) is exposed so every audio packet can carry a
/// snapshot of the state at its start; each packet then decodes on its
/// own and a lost BLE packet never corrupts the next one.
struct Adpcm {
    private static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024,
        3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]

    private static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8
    ]

    private(set) var predictor: Int = 0
    private(set) var index: Int = 0

    mutating func reset() {
        predictor = 0
        index = 0
    }

    /// Restore state from a packet header snapshot.
    mutating func setState(predictor: Int, index: Int) {
        self.predictor = Adpcm.clamp16(predictor)
        self.index = Adpcm.clampIndex(index)
    }

    private static func clamp16(_ v: Int) -> Int {
        if v > 32767 { return 32767 }
        if v < -32768 { return -32768 }
        return v
    }

    private static func clampIndex(_ v: Int) -> Int {
        if v < 0 { return 0 }
        if v > 88 { return 88 }
        return v
    }

    private mutating func encodeSample(_ sample: Int) -> Int {
        let step = Adpcm.stepTable[index]
        var diff = sample - predictor
        var code = 0
        if diff < 0 {
            code = 8
            diff = -diff
        }
        var delta = step >> 3
        if diff >= step {
            code |= 4
            diff -= step
            delta += step
        }
        if diff >= (step >> 1) {
            code |= 2
            diff -= (step >> 1)
            delta += (step >> 1)
        }
        if diff >= (step >> 2) {
            code |= 1
            delta += (step >> 2)
        }
        if (code & 8) != 0 {
            predictor -= delta
        } else {
            predictor += delta
        }
        predictor = Adpcm.clamp16(predictor)
        index = Adpcm.clampIndex(index + Adpcm.indexTable[code])
        return code
    }

    private mutating func decodeSample(_ code: Int) -> Int {
        let step = Adpcm.stepTable[index]
        var delta = step >> 3
        if (code & 4) != 0 { delta += step }
        if (code & 2) != 0 { delta += (step >> 1) }
        if (code & 1) != 0 { delta += (step >> 2) }
        if (code & 8) != 0 {
            predictor -= delta
        } else {
            predictor += delta
        }
        predictor = Adpcm.clamp16(predictor)
        index = Adpcm.clampIndex(index + Adpcm.indexTable[code])
        return predictor
    }

    /// Encode PCM samples into packed nibbles (low nibble first).
    /// An odd trailing sample is padded with a zero nibble, matching Java.
    mutating func encodeBlock(_ pcm: [Int16]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity((pcm.count + 1) / 2)
        var i = 0
        while i < pcm.count {
            let lo = encodeSample(Int(pcm[i]))
            var hi = 0
            if i + 1 < pcm.count {
                hi = encodeSample(Int(pcm[i + 1]))
            }
            out.append(UInt8(lo | (hi << 4)))
            i += 2
        }
        return out
    }

    /// Decode packed bytes into 2 * byteCount PCM samples.
    mutating func decodeBlock(_ data: [UInt8]) -> [Int16] {
        var out: [Int16] = []
        out.reserveCapacity(data.count * 2)
        for b in data {
            out.append(Int16(decodeSample(Int(b & 0x0F))))
            out.append(Int16(decodeSample(Int((b >> 4) & 0x0F))))
        }
        return out
    }
}
