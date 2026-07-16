import AppKit
import CoreGraphics
import IOKit.hid

final class HotkeyMonitor {
    var hotkey: Hotkey?
    var onKeyDown: (() -> Void)?
    var onKeyUp: (() -> Void)?
    var onEditRequested: (() -> Bool)?
    var isPaused = false {
        didSet {
            if isPaused {
                releaseIfNeeded()
            }
        }
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hidManager: IOHIDManager?
    private var keyIsDown = false

    var isRunning: Bool {
        guard let eventTap else { return false }
        return CGEvent.tapIsEnabled(tap: eventTap)
    }

    @discardableResult
    func start() -> Bool {
        stop()

        guard CGPreflightListenEventAccess() else {
            return false
        }

        let eventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(eventMask),
            callback: hotkeyEventCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)

        self.eventTap = eventTap
        runLoopSource = source
        startCreatorMicroMonitor()
        return true
    }

    func stop() {
        releaseIfNeeded()

        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }

        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }

        if let hidManager {
            IOHIDManagerUnscheduleFromRunLoop(
                hidManager,
                CFRunLoopGetMain(),
                CFRunLoopMode.commonModes.rawValue
            )
            IOHIDManagerClose(hidManager, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        runLoopSource = nil
        eventTap = nil
        hidManager = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            releaseIfNeeded()
            return Unmanaged.passUnretained(event)
        }

        guard !isPaused else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        if type == .keyDown {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let characters = NSEvent(cgEvent: event)?.characters
            if !isRepeat,
               Self.isEditShortcut(keyCode: keyCode, eventFlags: event.flags, characters: characters),
               onEditRequested?() == true {
                return Unmanaged.passUnretained(event)
            }
        }

        guard let hotkey else {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            guard !isRepeat,
                  !keyIsDown,
                  hotkey.matches(keyCode: keyCode, eventFlags: event.flags) else {
                break
            }
            keyIsDown = true
            onKeyDown?()

        case .keyUp:
            guard keyIsDown, hotkey.keyCode == keyCode else {
                break
            }
            keyIsDown = false
            onKeyUp?()

        case .flagsChanged:
            guard keyIsDown, hotkey.modifiers != 0 else { break }
            let currentModifiers = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
                .intersection(Hotkey.modifierMask)
            let requiredModifiers = NSEvent.ModifierFlags(rawValue: hotkey.modifiers)
            guard currentModifiers.intersection(requiredModifiers) != requiredModifiers else { break }
            keyIsDown = false
            onKeyUp?()

        default:
            break
        }

        return Unmanaged.passUnretained(event)
    }

    static func isEditShortcut(
        keyCode: UInt16,
        eventFlags: CGEventFlags,
        characters: String?
    ) -> Bool {
        if keyCode == 69 { return true } // Numeric keypad +
        if characters == "+" { return true }

        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(eventFlags.rawValue))
        return keyCode == 24 && modifiers.contains(.shift) // + on US keyboard layout
    }

    fileprivate func handleHIDValue(_ value: IOHIDValue) {
        guard !isPaused, let hotkey, let expectedUsage = hotkey.hidUsage else { return }

        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == 0x07,
              IOHIDElementGetUsage(element) == expectedUsage else {
            return
        }

        let isPressed = IOHIDValueGetIntegerValue(value) != 0
        if isPressed, !keyIsDown {
            keyIsDown = true
            onKeyDown?()
        } else if !isPressed, keyIsDown {
            keyIsDown = false
            onKeyUp?()
        }
    }

    private func startCreatorMicroMonitor() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey as String: 0x303A,
            kIOHIDProductIDKey as String: 0x8298
        ]

        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(
            manager,
            hotkeyHIDValueCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )
        IOHIDManagerScheduleWithRunLoop(
            manager,
            CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue
        )

        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(
                manager,
                CFRunLoopGetMain(),
                CFRunLoopMode.commonModes.rawValue
            )
            return
        }

        hidManager = manager
    }

    private func releaseIfNeeded() {
        guard keyIsDown else { return }
        keyIsDown = false
        onKeyUp?()
    }

    deinit {
        stop()
    }
}

private func hotkeyEventCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }

    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
    return monitor.handle(type: type, event: event)
}

private func hotkeyHIDValueCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    value: IOHIDValue
) {
    guard result == kIOReturnSuccess, let context else { return }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handleHIDValue(value)
}
