import AVFoundation
import Foundation

/// Upload audio for the lab relay. The local recovery file stays WAV.
/// FLAC is used only when it is smaller than WAV.
enum AudioUpload {
    struct Payload {
        var data: Data
        var contentType: String
        var seconds: Double
    }

    static func make(samples: [Float], sampleRate: Int = Int(AudioRecorder.targetSampleRate)) -> Payload {
        let wav = WAVEncoder.encode(samples: samples, sampleRate: sampleRate)
        let seconds = Double(samples.count) / Double(sampleRate)
        if let flac = encodeFLAC(samples: samples, sampleRate: sampleRate), flac.count < wav.count {
            return Payload(data: flac, contentType: "audio/flac", seconds: seconds)
        }
        return Payload(data: wav, contentType: "audio/wav", seconds: seconds)
    }

    private static func encodeFLAC(samples: [Float], sampleRate: Int) -> Data? {
        let pcm = WAVEncoder.encode(samples: samples, sampleRate: sampleRate)
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtype-\(UUID().uuidString).wav")
        let destination = source.deletingPathExtension().appendingPathExtension("flac")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        do {
            try pcm.write(to: source)
            let input = try AVAudioFile(forReading: source)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitDepthHintKey: 16
            ]
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length)) else {
                return nil
            }
            try input.read(into: buffer)
            do {
                let output = try AVAudioFile(forWriting: destination, settings: settings)
                try output.write(from: buffer)
            }
            return try Data(contentsOf: destination)
        } catch {
            return nil
        }
    }
}
