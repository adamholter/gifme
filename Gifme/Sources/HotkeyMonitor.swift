import AppKit
import Carbon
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
    private var carbonHandler: EventHandlerRef?
    private var recordingHotKey: EventHotKeyRef?
    private var editHotKeys: [EventHotKeyRef] = []
    private var keyIsDown = false

    private static let carbonSignature: OSType = 0x4749464D // GIFM
    private static let recordingHotKeyID: UInt32 = 1
    private static let keypadEditHotKeyID: UInt32 = 2
    private static let keyboardEditHotKeyID: UInt32 = 3

    var isRunning: Bool {
        if recordingHotKey != nil { return true }
        guard let eventTap else { return false }
        return CGEvent.tapIsEnabled(tap: eventTap)
    }

    @discardableResult
    func start() -> Bool {
        stop()

        let carbonStarted = startCarbonMonitor()
        if !carbonStarted, CGPreflightListenEventAccess() {
            startEventTap()
        }
        startCreatorMicroMonitor()
        return isRunning
    }

    private func startEventTap() {
        guard eventTap == nil else { return }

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
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)

        self.eventTap = eventTap
        runLoopSource = source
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

        if let recordingHotKey {
            UnregisterEventHotKey(recordingHotKey)
        }
        editHotKeys.forEach { _ = UnregisterEventHotKey($0) }
        if let carbonHandler {
            RemoveEventHandler(carbonHandler)
        }

        runLoopSource = nil
        eventTap = nil
        hidManager = nil
        recordingHotKey = nil
        editHotKeys = []
        carbonHandler = nil
    }

    func setEditHotKeysEnabled(_ isEnabled: Bool) {
        if isEnabled {
            guard carbonHandler != nil, editHotKeys.isEmpty else { return }
            registerEditHotKey(keyCode: 69, modifiers: 0, id: Self.keypadEditHotKeyID)
            registerEditHotKey(
                keyCode: 24,
                modifiers: UInt32(shiftKey),
                id: Self.keyboardEditHotKeyID
            )
        } else {
            editHotKeys.forEach { _ = UnregisterEventHotKey($0) }
            editHotKeys = []
        }
    }

    fileprivate func handleCarbonHotKey(event: EventRef) -> OSStatus {
        guard !isPaused else { return noErr }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr, hotKeyID.signature == Self.carbonSignature else {
            return status
        }

        let eventKind = GetEventKind(event)
        switch hotKeyID.id {
        case Self.recordingHotKeyID:
            if eventKind == UInt32(kEventHotKeyPressed), !keyIsDown {
                keyIsDown = true
                onKeyDown?()
            } else if eventKind == UInt32(kEventHotKeyReleased), keyIsDown {
                keyIsDown = false
                onKeyUp?()
            }
        case Self.keypadEditHotKeyID, Self.keyboardEditHotKeyID:
            if eventKind == UInt32(kEventHotKeyPressed) {
                _ = onEditRequested?()
            }
        default:
            break
        }
        return noErr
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

    private func startCarbonMonitor() -> Bool {
        let eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            )
        ]
        let handlerStatus = eventTypes.withUnsafeBufferPointer { buffer in
            InstallEventHandler(
                GetApplicationEventTarget(),
                carbonHotKeyHandler,
                buffer.count,
                buffer.baseAddress,
                Unmanaged.passUnretained(self).toOpaque(),
                &carbonHandler
            )
        }
        guard handlerStatus == noErr else { return false }

        if let hotkey {
            var reference: EventHotKeyRef?
            let identifier = EventHotKeyID(
                signature: Self.carbonSignature,
                id: Self.recordingHotKeyID
            )
            let registrationStatus = RegisterEventHotKey(
                UInt32(hotkey.keyCode),
                Self.carbonModifiers(for: hotkey),
                identifier,
                GetApplicationEventTarget(),
                0,
                &reference
            )
            if registrationStatus == noErr {
                recordingHotKey = reference
            }
        }

        return recordingHotKey != nil
    }

    private func registerEditHotKey(keyCode: UInt32, modifiers: UInt32, id: UInt32) {
        if let hotkey,
           UInt32(hotkey.keyCode) == keyCode,
           Self.carbonModifiers(for: hotkey) == modifiers {
            return
        }

        var reference: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: Self.carbonSignature, id: id)
        guard RegisterEventHotKey(
            keyCode,
            modifiers,
            identifier,
            GetApplicationEventTarget(),
            0,
            &reference
        ) == noErr,
        let reference else {
            return
        }
        editHotKeys.append(reference)
    }

    private static func carbonModifiers(for hotkey: Hotkey) -> UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: hotkey.modifiers)
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        return modifiers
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

private func carbonHotKeyHandler(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userData).takeUnretainedValue()
    return monitor.handleCarbonHotKey(event: event)
}
