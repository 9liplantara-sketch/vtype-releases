import Foundation

/// Packs 16 kHz mono Float32 samples into a 16-bit PCM WAV Groq can accept.
enum WAVEncoder {
    static func encode(samples: [Float], sampleRate: Int = Int(AudioRecorder.targetSampleRate)) -> Data {
        let pcm = pcm16(samples)
        var data = Data()
        data.reserveCapacity(44 + pcm.count)

        func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendUInt16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendUInt32(UInt32(36 + pcm.count))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1)            // PCM
        appendUInt16(1)            // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)            // block align
        appendUInt16(16)           // bits per sample
        appendASCII("data")
        appendUInt32(UInt32(pcm.count))
        data.append(pcm)
        return data
    }

    static func pcm16(_ samples: [Float]) -> Data {
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { raw in
            let dest = raw.bindMemory(to: Int16.self)
            for i in samples.indices {
                let clipped = max(-1, min(1, samples[i]))
                dest[i] = Int16((clipped * Float(Int16.max)).rounded())
            }
        }
        return data
    }
}
