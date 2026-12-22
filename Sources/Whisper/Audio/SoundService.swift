import AppKit

/// Distinct moments in the capture lifecycle that can play a quiet cue.
enum SoundEvent: String, CaseIterable, Identifiable {
    case start, stop, toggle, done

    var id: String { rawValue }

    var label: String {
        switch self {
        case .start: return "録音開始"
        case .stop:  return "録音停止"
        case .toggle: return "入力の切り替え"
        case .done:  return "文字起こし完了"
        }
    }

    var enabledKey: String { "sound.\(rawValue).enabled" }

    /// Completion and menu toggles stay quiet. Start and stop are the only
    /// cues a repeated dictation needs.
    var defaultEnabled: Bool {
        switch self {
        case .start, .stop: return true
        case .toggle, .done: return false
        }
    }
}

/// Short, soft cues generated in the app. These are not macOS alert sounds.
enum SoundService {
    static func play(_ event: SoundEvent) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: PrefKey.soundsEnabled),
              defaults.object(forKey: event.enabledKey) as? Bool ?? event.defaultEnabled else { return }
        play(event: event, volume: currentVolume)
    }

    static func preview(_ event: SoundEvent = .start, volume: Float? = nil) {
        play(event: event, volume: volume ?? currentVolume)
    }

    private static var currentVolume: Float {
        let stored = UserDefaults.standard.object(forKey: PrefKey.soundVolume) as? Double
        return Float(stored ?? 0.22)
    }

    private static var cache: [SoundEvent: NSSound] = [:]

    private static func play(event: SoundEvent, volume: Float) {
        let sound = cache[event] ?? make(event)
        cache[event] = sound
        sound.volume = max(0, min(1, volume))
        sound.play()
    }

    private static func make(_ event: SoundEvent) -> NSSound {
        let tone: (frequency: Double, milliseconds: Double)
        switch event {
        case .start: tone = (740, 42)
        case .stop: tone = (520, 56)
        case .toggle: tone = (640, 36)
        case .done: tone = (480, 48)
        }
        let data = wav(frequency: tone.frequency, milliseconds: tone.milliseconds)
        return NSSound(data: data) ?? NSSound(contentsOf: URL(fileURLWithPath: "/System/Library/Sounds/Pop.aiff"), byReference: true)!
    }

    private static func wav(frequency: Double, milliseconds: Double) -> Data {
        let sampleRate = 22_050.0
        let count = max(1, Int(sampleRate * milliseconds / 1000))
        var pcm = Data(count: count * 2)
        pcm.withUnsafeMutableBytes { raw in
            let dest = raw.bindMemory(to: Int16.self)
            for index in 0..<count {
                let time = Double(index) / sampleRate
                let envelope = sin(.pi * Double(index) / Double(count))
                let sample = sin(2 * .pi * frequency * time) * envelope * 0.22
                dest[index] = Int16(max(-1, min(1, sample)) * 12_000)
            }
        }
        var data = Data()
        func ascii(_ value: String) { data.append(contentsOf: value.utf8) }
        func u16(_ value: UInt16) { var le = value.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
        func u32(_ value: UInt32) { var le = value.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
        ascii("RIFF")
        u32(UInt32(36 + pcm.count))
        ascii("WAVE")
        ascii("fmt ")
        u32(16)
        u16(1)
        u16(1)
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2))
        u16(2)
        u16(16)
        ascii("data")
        u32(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
