import CoreGraphics
import Foundation

struct ShellAction: Equatable {
    let command: String
    let copySelection: Bool
}

enum ButtonAction {
    case mouseButton(UInt32)
    case keyCombo(key: CGKeyCode, modifiers: CGEventFlags)
    case shell(ShellAction)
    case passThrough
}

let syntheticEventMarker: Int64 = 0x4D52_5359_4E54

func makeKeyComboEvents(key: CGKeyCode, modifiers: CGEventFlags, source: CGEventSource?) -> [CGEvent] {
    var fixedModifiers = modifiers
    if modifiers.contains(.maskControl) {
        fixedModifiers.insert(.maskSecondaryFn)
    }

    return [true, false].compactMap { isDown in
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown) else {
            return nil
        }
        event.flags = fixedModifiers
        event.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        return event
    }
}

func postKeyCombo(key: CGKeyCode, modifiers: CGEventFlags, source: CGEventSource?) {
    let events = makeKeyComboEvents(key: key, modifiers: modifiers, source: source)
    guard events.count == 2 else { return }

    events[0].post(tap: .cghidEventTap)
    usleep(10000)
    events[1].post(tap: .cghidEventTap)
}

final class ShellActionExecutor {
    private static let copyKeyCode: CGKeyCode = 8

    private let queue = DispatchQueue(label: "mouse-remapper.shell-action")
    private let selectionCapture: SelectionCapture

    init(eventSource: CGEventSource?) {
        selectionCapture = SelectionCapture {
            postKeyCombo(key: Self.copyKeyCode, modifiers: .maskCommand, source: eventSource)
        }
    }

    func perform(_ action: ShellAction) {
        queue.async { [selectionCapture] in
            let selection = action.copySelection ? selectionCapture.capture() : nil
            ShellCommandRunner.run(action.command, selection: selection)
        }
    }
}

class EventHandler {
    private let config: Config
    private let buttonMap: [UInt32: ButtonAction]
    private let eventSource: CGEventSource?
    private let keyMap: [UInt16: ButtonAction]
    private let runShell: (ShellAction) -> Void

    var hasKeyMappings: Bool { !keyMap.isEmpty }

    init(config: Config, runShell: ((ShellAction) -> Void)? = nil) {
        self.config = config
        self.buttonMap = Self.buildButtonMap(from: config)
        self.keyMap = Self.buildKeyMap(from: config)
        let eventSource = CGEventSource(stateID: .hidSystemState)
        self.eventSource = eventSource
        if let runShell {
            self.runShell = runShell
        } else {
            let executor = ShellActionExecutor(eventSource: eventSource)
            self.runShell = executor.perform
        }
    }
    
    private static func buildButtonMap(from config: Config) -> [UInt32: ButtonAction] {
        var map: [UInt32: ButtonAction] = [:]
        for mapping in config.buttonMappings {
            map[mapping.button] = buildAction(mapping.action, source: "button \(mapping.button)")
        }
        return map
    }

    private static func buildKeyMap(from config: Config) -> [UInt16: ButtonAction] {
        var map: [UInt16: ButtonAction] = [:]
        for mapping in config.keyMappings ?? [] {
            let source = "key \(mapping.keyCode)"
            let action = buildAction(mapping.action, source: source)
            if case .mouseButton = action {
                print("Mouse button action is not supported for \(source); skipped")
                continue
            }
            map[mapping.keyCode] = action
        }
        return map
    }

    private static func buildAction(_ action: Config.ActionConfig, source: String) -> ButtonAction? {
        switch action.type {
        case "key":
            if let keyCode = action.keyCode {
                let modifiers = parseModifiers(action.modifiers ?? [])
                return .keyCombo(key: CGKeyCode(keyCode), modifiers: modifiers)
            }
        case "mouse":
            if let mouseButton = action.mouseButton {
                return .mouseButton(mouseButton)
            }
        case "shell":
            if let command = action.command,
               !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .shell(ShellAction(command: command, copySelection: action.copySelection ?? false))
            }
            print("Shell mapping for \(source) has no command; skipped")
        case "passthrough":
            return .passThrough
        default:
            print("Unknown action type: \(action.type)")
        }
        return nil
    }
    
    private static func parseModifiers(_ modifiers: [String]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for mod in modifiers {
            switch mod.lowercased() {
            case "control", "ctrl":
                flags.insert(.maskControl)
            case "shift":
                flags.insert(.maskShift)
            case "command", "cmd":
                flags.insert(.maskCommand)
            case "option", "alt":
                flags.insert(.maskAlternate)
            default:
                print("Unknown modifier: \(mod)")
            }
        }
        return flags
    }
    
    func handleEvent(_ event: CGEvent) -> CGEvent? {
        if event.getIntegerValueField(.eventSourceUserData) == syntheticEventMarker {
            return event
        }

        let type = event.type
        
        if type == .scrollWheel {
            return handleScrollEvent(event)
        }

        if type == .keyDown || type == .keyUp {
            return handleKeyEvent(event, isDown: type == .keyDown)
        }
        
        let buttonNumber = UInt32(event.getIntegerValueField(.mouseEventButtonNumber))
        
        guard let action = buttonMap[buttonNumber] else {
            if type == .otherMouseDown && buttonNumber > 2 {
                print("Button \(buttonNumber) pressed (unmapped)")
            }
            return event
        }
        
        let isDown = (type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown)
        
        switch action {
        case .mouseButton(let mappedButton):
            return remapToMouseButton(event: event, targetButton: mappedButton, isDown: isDown)
        case .keyCombo(let key, let modifiers):
            if isDown {
                sendKeyCombo(key: key, modifiers: modifiers)
            }
            return nil
        case .shell(let shellAction):
            if isDown {
                runShell(shellAction)
            }
            return nil
        case .passThrough:
            return event
        }
    }
    
    private func handleKeyEvent(_ event: CGEvent, isDown: Bool) -> CGEvent? {
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard let action = keyMap[keyCode] else {
            return event
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let fires = isDown && !isRepeat

        switch action {
        case .keyCombo(let key, let modifiers):
            if fires {
                sendKeyCombo(key: key, modifiers: modifiers)
            }
            return nil
        case .shell(let shellAction):
            if fires {
                runShell(shellAction)
            }
            return nil
        case .mouseButton, .passThrough:
            return event
        }
    }

    private func handleScrollEvent(_ event: CGEvent) -> CGEvent? {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        let isTrackpad = isContinuous != 0
        
        let shouldReverse = isTrackpad ? config.reverseTrackpadScroll : config.reverseMouseScroll
        
        if shouldReverse {
            let deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -deltaY)
            
            let pointDeltaY = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: -pointDeltaY)
        }
        
        return event
    }
    
    private func remapToMouseButton(event: CGEvent, targetButton: UInt32, isDown: Bool) -> CGEvent? {
        event.type = eventTypeForButton(targetButton, isDown: isDown)
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(targetButton))
        return event
    }
    
    private func sendKeyCombo(key: CGKeyCode, modifiers: CGEventFlags) {
        postKeyCombo(key: key, modifiers: modifiers, source: eventSource)
    }
    
    private func eventTypeForButton(_ button: UInt32, isDown: Bool) -> CGEventType {
        switch button {
        case 0:
            return isDown ? .leftMouseDown : .leftMouseUp
        case 1:
            return isDown ? .rightMouseDown : .rightMouseUp
        default:
            return isDown ? .otherMouseDown : .otherMouseUp
        }
    }
    
    var mappingDescription: String {
        var lines: [String] = []
        for (button, action) in buttonMap.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(buttonName(button)) -> \(actionDescription(action))")
        }
        for (keyCode, action) in keyMap.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(keyName(keyCode)) -> \(actionDescription(action))")
        }
        return lines.joined(separator: "\n")
    }
    
    private func buttonName(_ button: UInt32) -> String {
        switch button {
        case 0: return "Left (0)"
        case 1: return "Right (1)"
        case 2: return "Middle (2)"
        case 3: return "Back (3)"
        case 4: return "Forward (4)"
        default: return "Button \(button)"
        }
    }
    
    private func actionDescription(_ action: ButtonAction) -> String {
        switch action {
        case .mouseButton(let button):
            return "Mouse \(buttonName(button))"
        case .keyCombo(let key, let modifiers):
            var parts: [String] = []
            if modifiers.contains(.maskControl) { parts.append("Ctrl") }
            if modifiers.contains(.maskShift) { parts.append("Shift") }
            if modifiers.contains(.maskAlternate) { parts.append("Option") }
            if modifiers.contains(.maskCommand) { parts.append("Cmd") }
            parts.append(keyName(key))
            return parts.joined(separator: "+")
        case .shell(let shellAction):
            let selection = shellAction.copySelection ? " (with selection)" : ""
            return "Shell\(selection): \(shellAction.command)"
        case .passThrough:
            return "Pass through"
        }
    }
    
    private func keyName(_ keyCode: CGKeyCode) -> String {
        switch keyCode {
        case 123: return "Left Arrow"
        case 124: return "Right Arrow"
        case 125: return "Down Arrow"
        case 126: return "Up Arrow"
        case 53: return "Escape"
        case 48: return "Tab"
        case 49: return "Space"
        case 51: return "Delete"
        case 36: return "Return"
        case 79: return "F18"
        default: return "Key \(keyCode)"
        }
    }
}
