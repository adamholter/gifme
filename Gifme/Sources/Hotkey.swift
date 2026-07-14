import AppKit

struct Hotkey: Codable, Equatable {
    static let modifierMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    let keyCode: UInt16
    let modifiers: UInt
    let keyName: String

    init(event: NSEvent) {
        keyCode = event.keyCode
        modifiers = event.modifierFlags.intersection(Self.modifierMask).rawValue
        keyName = Self.keyName(for: event)
    }

    var displayName: String {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var name = ""

        if flags.contains(.control) { name += "⌃" }
        if flags.contains(.option) { name += "⌥" }
        if flags.contains(.shift) { name += "⇧" }
        if flags.contains(.command) { name += "⌘" }

        return name + keyName
    }

    var hidUsage: UInt32? {
        guard keyName.first == "F",
              let number = Int(keyName.dropFirst()) else {
            return nil
        }

        switch number {
        case 1...12:
            return UInt32(0x3A + number - 1)
        case 13...24:
            return UInt32(0x68 + number - 13)
        default:
            return nil
        }
    }

    func matches(keyCode: UInt16, eventFlags: CGEventFlags) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: UInt(eventFlags.rawValue))
            .intersection(Self.modifierMask)
        return self.keyCode == keyCode && modifiers == flags.rawValue
    }

    private static func keyName(for event: NSEvent) -> String {
        switch event.keyCode {
        case 36: return "Return"
        case 48: return "Tab"
        case 49: return "Space"
        case 51: return "Delete"
        case 53: return "Escape"
        case 76: return "Enter"
        case 115: return "Home"
        case 116: return "Page Up"
        case 117: return "Forward Delete"
        case 119: return "End"
        case 121: return "Page Down"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: break
        }

        if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first {
            let value = scalar.value
            let firstFunctionKey: UInt32 = 0xF704
            let lastFunctionKey: UInt32 = 0xF726

            if (firstFunctionKey...lastFunctionKey).contains(value) {
                return "F\(value - firstFunctionKey + 1)"
            }

            let character = String(scalar).uppercased()
            if !character.isEmpty {
                return character
            }
        }

        return "Key \(event.keyCode)"
    }
}
