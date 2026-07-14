import Foundation
import IOKit.hid

private let creatorMicroVendorID = 0x303A
private let creatorMicroProductID = 0x8298
private let keyboardUsagePage: UInt32 = 0x07

private func keyName(for usage: UInt32) -> String {
    if (0x04...0x1D).contains(usage),
       let scalar = UnicodeScalar(usage - 0x04 + 0x41) {
        return String(Character(scalar))
    }

    if (0x1E...0x27).contains(usage) {
        let numbers = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        return numbers[Int(usage - 0x1E)]
    }

    if (0x3A...0x45).contains(usage) {
        return "F\(usage - 0x3A + 1)"
    }

    if (0x68...0x73).contains(usage) {
        return "F\(usage - 0x68 + 13)"
    }

    switch usage {
    case 0x01: return "ErrorRollOver"
    case 0x28: return "Return"
    case 0x29: return "Escape"
    case 0x2A: return "Delete"
    case 0x2B: return "Tab"
    case 0x2C: return "Space"
    case 0x4F: return "Right Arrow"
    case 0x50: return "Left Arrow"
    case 0x51: return "Down Arrow"
    case 0x52: return "Up Arrow"
    case 0xE0: return "Left Control"
    case 0xE1: return "Left Shift"
    case 0xE2: return "Left Option"
    case 0xE3: return "Left Command"
    case 0xE4: return "Right Control"
    case 0xE5: return "Right Shift"
    case 0xE6: return "Right Option"
    case 0xE7: return "Right Command"
    default: return "Unknown"
    }
}

private let deviceCallback: IOHIDDeviceCallback = { _, result, _, device in
    guard result == kIOReturnSuccess else { return }
    let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
        ?? "Creator Micro 2"
    print("Connected: \(product)")
    print("Press keys on the device. F14 should appear as page=0x07 usage=0x69.")
}

private let removalCallback: IOHIDDeviceCallback = { _, _, _, _ in
    print("Device disconnected")
}

private let valueCallback: IOHIDValueCallback = { _, result, _, value in
    guard result == kIOReturnSuccess else { return }

    let element = IOHIDValueGetElement(value)
    let usagePage = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)
    let integerValue = IOHIDValueGetIntegerValue(value)

    guard usagePage == keyboardUsagePage else {
        print(String(
            format: "RAW     page=0x%02X usage=0x%02X value=%ld",
            usagePage,
            usage,
            integerValue
        ))
        return
    }

    let action = integerValue == 0 ? "UP  " : "DOWN"
    print(String(
        format: "%@  page=0x%02X usage=0x%02X  %@",
        action,
        usagePage,
        usage,
        keyName(for: usage)
    ))
}

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
let matching: [String: Any] = [
    kIOHIDVendorIDKey as String: creatorMicroVendorID,
    kIOHIDProductIDKey as String: creatorMicroProductID
]

IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
IOHIDManagerRegisterDeviceMatchingCallback(manager, deviceCallback, nil)
IOHIDManagerRegisterDeviceRemovalCallback(manager, removalCallback, nil)
IOHIDManagerRegisterInputValueCallback(manager, valueCallback, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
guard openResult == kIOReturnSuccess else {
    fputs("Could not open the HID device (IOReturn \(openResult)).\n", stderr)
    fputs("Allow your terminal under System Settings > Privacy & Security > Input Monitoring.\n", stderr)
    exit(1)
}

setbuf(stdout, nil)
print("Watching Creator Micro 2 (VID 0x303A, PID 0x8298)...")

if let secondsIndex = CommandLine.arguments.firstIndex(of: "--seconds"),
   CommandLine.arguments.indices.contains(secondsIndex + 1),
   let seconds = TimeInterval(CommandLine.arguments[secondsIndex + 1]) {
    Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
        print("Finished monitoring.")
        CFRunLoopStop(CFRunLoopGetMain())
    }
}

CFRunLoopRun()
IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
