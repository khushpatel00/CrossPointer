//
//  InputRateScheduler.swift
//  CrossPointer Mac
//
//  Accumulates physical pointer movement immediately at native hardware cadence
//  and dispatches coalesced relative deltas at 30 Hz, 60 Hz, or 120 Hz while
//  idle-quiet (zero packets when no movement occurs).
//  Critical button/keyboard/scroll transitions bypass pacing and flush immediately.
//

import Foundation
import os

class InputRateScheduler {
    private var lock = os_unfair_lock_s()
    private var pendingDX: Int = 0
    private var pendingDY: Int = 0
    private var currentButtonMask: UInt8 = 0
    private var currentModifiers: UInt32 = 0
    private var isActive = false
    private var targetFrequency: InputFrequencyMode = .hz120
    private var lastFlushNs: UInt64 = 0

    private let timerQueue = DispatchQueue(label: "com.crosspointer.ratescheduler", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    var onFlushMovement: ((Int16, Int16, UInt8) -> Void)?
    var onFlushCriticalEvent: ((InputEventPayload) -> Void)?
    var onStateSync: ((UInt8, UInt32) -> Void)?
    var onEventCaptured: (() -> Void)?

    private var syncTickCounter = 0

    func setFrequency(_ mode: InputFrequencyMode) {
        os_unfair_lock_lock(&lock)
        let changed = (targetFrequency != mode)
        targetFrequency = mode
        let active = isActive
        os_unfair_lock_unlock(&lock)

        if changed && active {
            timerQueue.async { [weak self] in
                self?.restartTimer(for: mode)
            }
        }
    }

    func start() {
        os_unfair_lock_lock(&lock)
        guard !isActive else {
            os_unfair_lock_unlock(&lock)
            return
        }
        isActive = true
        let mode = targetFrequency
        os_unfair_lock_unlock(&lock)

        timerQueue.async { [weak self] in
            self?.restartTimer(for: mode)
        }
    }

    func stop() {
        os_unfair_lock_lock(&lock)
        isActive = false
        pendingDX = 0
        pendingDY = 0
        currentButtonMask = 0
        currentModifiers = 0
        os_unfair_lock_unlock(&lock)

        timerQueue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    func recordMovement(deltaX: Int, deltaY: Int) {
        guard deltaX != 0 || deltaY != 0 else { return }
        onEventCaptured?()

        var immediateDX: Int16 = 0
        var immediateDY: Int16 = 0
        var immediateMask: UInt8 = 0
        var shouldSendImmediately = false

        os_unfair_lock_lock(&lock)
        pendingDX += deltaX
        pendingDY += deltaY

        let now = DispatchTime.now().uptimeNanoseconds
        let minInterval = targetFrequency.intervalNanoseconds
        if now >= lastFlushNs && (now - lastFlushNs) >= minInterval {
            immediateDX = Int16(clamping: pendingDX)
            immediateDY = Int16(clamping: pendingDY)
            pendingDX -= Int(immediateDX)
            pendingDY -= Int(immediateDY)
            immediateMask = currentButtonMask
            lastFlushNs = now
            shouldSendImmediately = (immediateDX != 0 || immediateDY != 0)
        }
        os_unfair_lock_unlock(&lock)

        if shouldSendImmediately {
            onFlushMovement?(immediateDX, immediateDY, immediateMask)
        }
    }

    func sendCriticalButton(button: MouseButton, pressed: Bool, modifiers: UInt32) {
        onEventCaptured?()

        let bit: UInt8 = (button.rawValue >= 1 && button.rawValue <= 5) ? UInt8(1 << (button.rawValue - 1)) : 0
        var pendingX: Int16 = 0
        var pendingY: Int16 = 0
        var mask: UInt8 = 0

        os_unfair_lock_lock(&lock)
        if pressed {
            currentButtonMask |= bit
        } else {
            currentButtonMask &= ~bit
        }
        currentModifiers = modifiers
        pendingX = Int16(clamping: pendingDX)
        pendingY = Int16(clamping: pendingDY)
        pendingDX -= Int(pendingX)
        pendingDY -= Int(pendingY)
        mask = currentButtonMask
        lastFlushNs = DispatchTime.now().uptimeNanoseconds
        os_unfair_lock_unlock(&lock)

        // Flush any accumulated movement before button press/release so clicks land at exact cursor spot
        if pendingX != 0 || pendingY != 0 {
            onFlushMovement?(pendingX, pendingY, mask)
        }

        let payload = InputEventPayload(
            eventType: pressed ? .mouseDown : .mouseUp,
            button: button,
            x: 0,
            y: 0,
            deltaX: 0,
            deltaY: 0,
            modifiers: modifiers,
            keyCode: 0,
            reserved: 0
        )
        onFlushCriticalEvent?(payload)
    }

    func sendCriticalScroll(deltaX: Int16, deltaY: Int16, modifiers: UInt32, isMomentum: Bool) {
        onEventCaptured?()
        let payload = InputEventPayload(
            eventType: .scroll,
            button: .left,
            x: 0,
            y: 0,
            deltaX: deltaX,
            deltaY: deltaY,
            modifiers: modifiers,
            keyCode: 0,
            reserved: isMomentum ? 1 : 0
        )
        onFlushCriticalEvent?(payload)
    }

    func sendCriticalKey(keyCode: UInt16, pressed: Bool, modifiers: UInt32) {
        onEventCaptured?()
        os_unfair_lock_lock(&lock)
        currentModifiers = modifiers
        os_unfair_lock_unlock(&lock)

        let payload = InputEventPayload(
            eventType: pressed ? .keyDown : .keyUp,
            button: .left,
            x: 0,
            y: 0,
            deltaX: 0,
            deltaY: 0,
            modifiers: modifiers,
            keyCode: keyCode,
            reserved: 0
        )
        onFlushCriticalEvent?(payload)
    }

    private func restartTimer(for mode: InputFrequencyMode) {
        timer?.cancel()
        timer = nil

        let src = DispatchSource.makeTimerSource(flags: .strict, queue: timerQueue)
        let ns = Int(mode.intervalNanoseconds)
        src.schedule(deadline: .now() + .nanoseconds(ns), repeating: .nanoseconds(ns), leeway: .microseconds(250))
        src.setEventHandler { [weak self] in
            self?.onTick()
        }
        timer = src
        src.resume()
    }

    private func onTick() {
        var dx: Int16 = 0
        var dy: Int16 = 0
        var mask: UInt8 = 0
        var mods: UInt32 = 0
        var shouldSync = false

        os_unfair_lock_lock(&lock)
        guard isActive else {
            os_unfair_lock_unlock(&lock)
            return
        }

        let now = DispatchTime.now().uptimeNanoseconds
        let minInterval = targetFrequency.intervalNanoseconds
        let readyForFlush = now >= lastFlushNs && (now - lastFlushNs) >= (minInterval &- min(minInterval / 8, 500_000))

        if readyForFlush && (pendingDX != 0 || pendingDY != 0) {
            dx = Int16(clamping: pendingDX)
            dy = Int16(clamping: pendingDY)
            pendingDX -= Int(dx)
            pendingDY -= Int(dy)
            lastFlushNs = now
        }
        mask = currentButtonMask
        mods = currentModifiers

        syncTickCounter += 1
        let syncIntervalTicks = max(1, targetFrequency.rawValue / 2) // ~500 ms periodic state sync
        if syncTickCounter >= syncIntervalTicks {
            syncTickCounter = 0
            shouldSync = true
        }
        os_unfair_lock_unlock(&lock)

        if dx != 0 || dy != 0 {
            onFlushMovement?(dx, dy, mask)
        }
        if shouldSync {
            onStateSync?(mask, mods)
        }
    }
}
