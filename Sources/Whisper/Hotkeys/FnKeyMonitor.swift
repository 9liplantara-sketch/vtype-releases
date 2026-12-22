import AppKit
import Carbon.HIToolbox

/// Observes the physical fn/Globe key and reports "hold" (push-to-talk) and
/// "double-tap" gestures.
///
/// Notes:
/// - We filter on the physical key code (kVK_Function == 63) on flagsChanged,
///   NOT the `.function` modifier flag, which also fires for arrow/F/nav keys.
/// - A lone fn/Globe press is consumed so the emoji panel does not open.
///   Combinations such as fn+arrow are replayed to macOS.
/// - Input Monitoring is required to see the key. Accessibility is required
///   to consume it; without that the tap stays listen-only.
@MainActor
final class FnKeyMonitor {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    /// fn was held and then another key was pressed: the user wanted fn+arrow
    /// or fn+delete, not a dictation. Whatever `onDown` started should be
    /// dropped; `onUp` does not follow.
    var onInterrupted: (() -> Void)?

    var isTapActive: Bool { tap != nil }
    /// True when a lone fn press is swallowed before macOS can open emoji.
    private(set) var consumesLoneFn = false

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var healthTimer: Timer?
    private var isDown = false
    private var interrupted = false
    private var downAt: CFAbsoluteTime = 0
    /// Key codes the keyboard sends as part of pressing fn itself, learned
    /// per hold: anything that arrives in the same instant as the press.
    private var ownKeyCodes: Set<Int64> = []
    /// A second key pressed by a person lands later than this after fn.
    private let chordGrace: CFTimeInterval = 0.06
    private var lastTapTime: CFAbsoluteTime = 0
    private let doubleTapWindow: CFTimeInterval = 0.35
    /// Synthetic fn events we post so a chord still reaches macOS.
    private var replaying = false
    private let replayMarker: Int64 = 0x56545950

    private let fnKeyCode: Int64 = Int64(kVK_Function)
    /// Some keyboards and remappers (Karabiner) send the Globe key as this key
    /// code alongside the fn flag. It is the same key, not a second one.
    private let globeKeyCode: Int64 = 179

    func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let canConsume = AXIsProcessTrusted()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: canConsume ? .defaultTap : .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<FnKeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                switch type {
                case .flagsChanged, .keyDown:
                    let consume = monitor.handle(type: type, event: event)
                    if consume { return nil }
                case .tapDisabledByTimeout, .tapDisabledByUserInput:
                    DevLog.write("fn: tap disabled, reenabling")
                    monitor.reenable()
                default:
                    break
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: selfPtr
        ) else {
            NSLog("FnKeyMonitor: failed to create event tap (Input Monitoring permission?)")
            DevLog.write("fn: tap create failed consumeRequested=\(canConsume)")
            return
        }

        self.tap = tap
        consumesLoneFn = canConsume
        DevLog.write("fn: tap started consume=\(canConsume) ax=\(AXIsProcessTrusted())")
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        healthTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let tap = self?.tap, !CGEvent.tapIsEnabled(tap: tap) else { return }
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
    }

    func stop() {
        healthTimer?.invalidate()
        healthTimer = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        isDown = false
        interrupted = false
        consumesLoneFn = false
    }

    private nonisolated func reenable() {
        Task { @MainActor in
            if let tap = self.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        }
    }

    /// Returns true when the event should be swallowed.
    private nonisolated func handle(type: CGEventType, event: CGEvent) -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { self.handleOnMain(type: type, event: event) }
        }
        var consume = false
        DispatchQueue.main.sync {
            consume = self.handleOnMain(type: type, event: event)
        }
        return consume
    }

    private func handleOnMain(type: CGEventType, event: CGEvent) -> Bool {
        if replaying { return false }
        if event.getIntegerValueField(.eventSourceUserData) == replayMarker { return false }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let fnActive = event.flags.contains(.maskSecondaryFn)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let consumeLone = consumesLoneFn
        if type == .flagsChanged || isFnKey(keyCode) || fnActive {
            DevLog.write("fn: event type=\(type == .flagsChanged ? "flags" : "keyDown") key=\(keyCode) fnFlag=\(fnActive) isDown=\(isDown) consume=\(consumeLone)")
        }

        if type == .keyDown {
            // macOS can send the Globe key as keyDown 179 after fn is released.
            // Passing that event on lets the emoji panel open.
            if keyCode == globeKeyCode, consumeLone, !interrupted, !isDown {
                DevLog.write("fn: swallowed globe keyDown after release")
                return true
            }
            guard isDown, !interrupted,
                  !isFnKey(keyCode) else { return false }
            if CFAbsoluteTimeGetCurrent() - downAt < chordGrace {
                ownKeyCodes.insert(keyCode)
                DevLog.write("fn: key \(keyCode) arrived with the press, ignored")
                return false
            }
            guard !isRepeat, !ownKeyCodes.contains(keyCode) else { return false }
            DevLog.write("fn: interrupted by key \(keyCode)")
            interrupted = true
            lastTapTime = 0
            onInterrupted?()
            if consumeLone {
                replayFn(down: true)
            }
            return false
        }

        guard isFnKey(keyCode) else { return false }

        if fnActive && !isDown {
            isDown = true
            interrupted = false
            downAt = CFAbsoluteTimeGetCurrent()
            ownKeyCodes = []
            DevLog.write("fn: down")
            DevLog.write("fn: calling onDown consume=\(consumeLone)")
            onDown?()
            DevLog.write("fn: onDown finished, swallowing=\(consumeLone)")
            return consumeLone
        }
        if !fnActive && isDown {
            isDown = false
            DevLog.write("fn: up after \(Int((CFAbsoluteTimeGetCurrent() - downAt) * 1000)) ms, interrupted=\(interrupted)")
            if interrupted {
                interrupted = false
                if consumeLone { replayFn(down: false) }
                return consumeLone
            }
            DevLog.write("fn: calling onUp consume=\(consumeLone)")
            onUp?()
            DevLog.write("fn: onUp finished, swallowing=\(consumeLone)")
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastTapTime <= doubleTapWindow {
                onDoubleTap?()
                lastTapTime = 0
            } else {
                lastTapTime = now
            }
            return consumeLone
        }
        return consumeLone && isFnKey(keyCode)
    }

    private func isFnKey(_ keyCode: Int64) -> Bool {
        keyCode == fnKeyCode || keyCode == globeKeyCode
    }

    private func replayFn(down: Bool) {
        replaying = true
        defer { replaying = false }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Function), keyDown: down)
        else { return }
        event.type = .flagsChanged
        event.flags = down ? .maskSecondaryFn : []
        event.setIntegerValueField(.eventSourceUserData, value: replayMarker)
        event.post(tap: .cgSessionEventTap)
    }
}
