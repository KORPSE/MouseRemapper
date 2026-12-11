import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import MouseRemapper

private func config(_ mappings: [Config.ButtonMapping]) -> Config {
    Config(reverseMouseScroll: false, reverseTrackpadScroll: false, buttonMappings: mappings)
}

private func shellMapping(button: UInt32, command: String?, copySelection: Bool? = nil) -> Config.ButtonMapping {
    Config.ButtonMapping(
        button: button,
        action: Config.ActionConfig(
            type: "shell", keyCode: nil, modifiers: nil, mouseButton: nil,
            command: command, copySelection: copySelection
        )
    )
}

private func otherMouseEvent(button: Int64, down: Bool) -> CGEvent {
    let event = CGEvent(
        mouseEventSource: nil,
        mouseType: down ? .otherMouseDown : .otherMouseUp,
        mouseCursorPosition: .zero,
        mouseButton: .center
    )!
    event.setIntegerValueField(.mouseEventButtonNumber, value: button)
    return event
}

private final class ShellCalls {
    var calls: [ShellAction] = []
}

private func makeHandler(_ mappings: [Config.ButtonMapping]) -> (EventHandler, ShellCalls) {
    let recorded = ShellCalls()
    let handler = EventHandler(config: config(mappings)) { action in
        recorded.calls.append(action)
    }
    return (handler, recorded)
}

private func temporaryPasteboard() -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("mouse-remapper-tests-\(UUID().uuidString)"))
}

private func runToCompletion(_ command: String, selection: String?) -> String {
    let output = Pipe()
    let process = ShellCommandRunner.run(command, selection: selection, standardOutput: output)
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process?.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

// MARK: - Config

@Test func shellActionDecodesFromJSON() throws {
    let json = """
    {
      "reverseMouseScroll": false,
      "reverseTrackpadScroll": false,
      "buttonMappings": [
        { "button": 6, "action": { "type": "shell", "command": "open https://example.com", "copySelection": true } }
      ]
    }
    """.data(using: .utf8)!

    let action = try JSONDecoder().decode(Config.self, from: json).buttonMappings[0].action

    #expect(action.type == "shell")
    #expect(action.command == "open https://example.com")
    #expect(action.copySelection == true)
}

@Test func existingActionsDecodeWithoutShellFields() throws {
    let json = """
    { "reverseMouseScroll": true, "reverseTrackpadScroll": false,
      "buttonMappings": [ { "button": 3, "action": { "type": "key", "keyCode": 124 } } ] }
    """.data(using: .utf8)!

    let action = try JSONDecoder().decode(Config.self, from: json).buttonMappings[0].action

    #expect(action.command == nil)
    #expect(action.copySelection == nil)
}

@Test func shellFieldsAreOmittedWhenEncodingOtherActions() throws {
    let data = try JSONEncoder().encode(Config.createDefault())
    let text = String(decoding: data, as: UTF8.self)

    #expect(!text.contains("command"))
    #expect(!text.contains("copySelection"))
}

// MARK: - EventHandler

@Test func shellButtonRunsCommandOnMouseDownAndSwallowsBothEvents() {
    let (handler, recorded) = makeHandler([
        shellMapping(button: 6, command: "echo hi", copySelection: true),
    ])

    #expect(handler.handleEvent(otherMouseEvent(button: 6, down: true)) == nil)
    #expect(handler.handleEvent(otherMouseEvent(button: 6, down: false)) == nil)

    #expect(recorded.calls == [ShellAction(command: "echo hi", copySelection: true)])
}

@Test func shellOptionsDefaultToOff() {
    let (handler, recorded) = makeHandler([shellMapping(button: 6, command: "echo hi")])

    _ = handler.handleEvent(otherMouseEvent(button: 6, down: true))

    #expect(recorded.calls == [ShellAction(command: "echo hi", copySelection: false)])
}

@Test(arguments: [nil, "", "   \n"])
func shellMappingWithoutCommandIsSkipped(command: String?) {
    let (handler, recorded) = makeHandler([shellMapping(button: 6, command: command)])
    let event = otherMouseEvent(button: 6, down: true)

    #expect(handler.handleEvent(event) === event)
    #expect(recorded.calls.isEmpty)
    #expect(!handler.mappingDescription.contains("Button 6"))
}

@Test func unmappedButtonPassesThroughWithoutRunningShell() {
    let (handler, recorded) = makeHandler([shellMapping(button: 6, command: "echo hi")])
    let event = otherMouseEvent(button: 7, down: true)

    #expect(handler.handleEvent(event) === event)
    #expect(recorded.calls.isEmpty)
}

@Test func mappingDescriptionShowsShellCommand() {
    let (handler, _) = makeHandler([
        shellMapping(button: 6, command: "echo a", copySelection: true),
        shellMapping(button: 7, command: "echo b"),
    ])

    #expect(handler.mappingDescription.contains("Button 6 -> Shell (with selection): echo a"))
    #expect(handler.mappingDescription.contains("Button 7 -> Shell: echo b"))
}

// MARK: - ShellCommandRunner

@Test func runnerPassesSelectionOnStdinAndInEnvironment() {
    let output = runToCompletion("cat; printf '|%s' \"$MR_SELECTION\"", selection: "ABC-123 fix")

    #expect(output == "ABC-123 fix|ABC-123 fix")
}

@Test func runnerGivesEmptySelectionWhenNoneCaptured() {
    let output = runToCompletion("cat; printf '|%s' \"$MR_SELECTION\"", selection: nil)

    #expect(output == "|")
}

@Test func runnerSurvivesCommandThatIgnoresLargeStdin() {
    let big = String(repeating: "x", count: 1_000_000)

    let output = runToCompletion("echo done", selection: big)

    #expect(output == "done\n")
}

@Test func runnerReportsNonZeroExitWithoutCrashing() {
    let process = ShellCommandRunner.run("exit 3", selection: nil)
    process?.waitUntilExit()

    #expect(process?.terminationStatus == 3)
}

@Test func environmentPrependsHomebrewToPath() {
    let env = ShellCommandRunner.environment(selection: "s", base: ["PATH": "/usr/bin:/bin"])

    #expect(env["PATH"] == "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
    #expect(env["MR_SELECTION"] == "s")
}

@Test func environmentFallsBackToSystemPathWhenMissing() {
    let env = ShellCommandRunner.environment(selection: nil, base: [:])

    #expect(env["PATH"] == "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
    #expect(env["MR_SELECTION"] == "")
}

// MARK: - SelectionCapture

@Test func accessibilitySelectionIsUsedWithoutTouchingClipboard() {
    let pasteboard = temporaryPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    let changeCount = pasteboard.changeCount
    var copySent = false

    let capture = SelectionCapture(
        pasteboard: pasteboard,
        readSelection: { "ABC-1" },
        sendCopy: { copySent = true }
    )

    #expect(capture.capture() == "ABC-1")
    #expect(!copySent)
    #expect(pasteboard.changeCount == changeCount)
}

@Test func clipboardFallbackReturnsCopiedTextAndRestoresClipboard() {
    let pasteboard = temporaryPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)

    let capture = SelectionCapture(pasteboard: pasteboard, readSelection: { nil }) {
        pasteboard.clearContents()
        pasteboard.setString("ABC-123", forType: .string)
    }

    #expect(capture.capture() == "ABC-123")
    #expect(pasteboard.string(forType: .string) == "original")
}

@Test func clipboardFallbackRestoresEveryTypeOfEveryItem() {
    let pasteboard = temporaryPasteboard()
    defer { pasteboard.releaseGlobally() }
    let custom = NSPasteboard.PasteboardType("com.example.custom")
    let first = NSPasteboardItem()
    first.setString("plain", forType: .string)
    first.setData(Data([1, 2, 3]), forType: custom)
    let second = NSPasteboardItem()
    second.setString("second", forType: .string)
    pasteboard.clearContents()
    pasteboard.writeObjects([first, second])

    let capture = SelectionCapture(pasteboard: pasteboard, readSelection: { nil }) {
        pasteboard.clearContents()
        pasteboard.setString("copied", forType: .string)
    }

    #expect(capture.capture() == "copied")
    let items = pasteboard.pasteboardItems ?? []
    #expect(items.count == 2)
    #expect(items.first?.string(forType: .string) == "plain")
    #expect(items.first?.data(forType: custom) == Data([1, 2, 3]))
    #expect(items.last?.string(forType: .string) == "second")
}

@Test func clipboardFallbackReturnsNilAndLeavesClipboardWhenNothingCopied() {
    let pasteboard = temporaryPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    let changeCount = pasteboard.changeCount

    let capture = SelectionCapture(pasteboard: pasteboard, timeout: 0.05, readSelection: { nil }) {}

    #expect(capture.capture() == nil)
    #expect(pasteboard.changeCount == changeCount)
    #expect(pasteboard.string(forType: .string) == "original")
}

@Test func clipboardFallbackRestoresWhenCopyProducedNoText() {
    let pasteboard = temporaryPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)

    let capture = SelectionCapture(pasteboard: pasteboard, timeout: 0.05, readSelection: { nil }) {
        pasteboard.clearContents()
    }

    #expect(capture.capture() == nil)
    #expect(pasteboard.string(forType: .string) == "original")
}

@Test func clipboardFallbackRestoresEmptyClipboard() {
    let pasteboard = temporaryPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()

    let capture = SelectionCapture(pasteboard: pasteboard, readSelection: { nil }) {
        pasteboard.clearContents()
        pasteboard.setString("copied", forType: .string)
    }

    #expect(capture.capture() == "copied")
    #expect(pasteboard.string(forType: .string) == nil)
}

// MARK: - Key mappings

private let f18: UInt16 = 79

private func keyEvent(_ keyCode: UInt16, down: Bool, autorepeat: Bool = false) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down)!
    event.setIntegerValueField(.keyboardEventAutorepeat, value: autorepeat ? 1 : 0)
    return event
}

private func keyMapping(_ keyCode: UInt16, _ action: Config.ActionConfig) -> Config.KeyMapping {
    Config.KeyMapping(keyCode: keyCode, action: action)
}

private func shellActionConfig(_ command: String?, copySelection: Bool? = nil) -> Config.ActionConfig {
    Config.ActionConfig(
        type: "shell", keyCode: nil, modifiers: nil, mouseButton: nil,
        command: command, copySelection: copySelection
    )
}

private func makeKeyHandler(_ mappings: [Config.KeyMapping]) -> (EventHandler, ShellCalls) {
    let recorded = ShellCalls()
    var cfg = config([])
    cfg.keyMappings = mappings
    let handler = EventHandler(config: cfg) { action in
        recorded.calls.append(action)
    }
    return (handler, recorded)
}

@Test func keyMappingsDecodeFromJSON() throws {
    let json = """
    { "reverseMouseScroll": true, "reverseTrackpadScroll": false, "buttonMappings": [],
      "keyMappings": [ { "keyCode": 79, "action": { "type": "shell", "command": "echo hi", "copySelection": true } } ] }
    """.data(using: .utf8)!

    let mapping = try #require(try JSONDecoder().decode(Config.self, from: json).keyMappings?.first)

    #expect(mapping.keyCode == 79)
    #expect(mapping.action.command == "echo hi")
}

@Test func configWithoutKeyMappingsStillDecodes() throws {
    let json = """
    { "reverseMouseScroll": true, "reverseTrackpadScroll": false, "buttonMappings": [] }
    """.data(using: .utf8)!

    #expect(try JSONDecoder().decode(Config.self, from: json).keyMappings == nil)
}

@Test func mappedKeyRunsShellOnceAndSwallowsDownRepeatAndUp() {
    let (handler, recorded) = makeKeyHandler([keyMapping(f18, shellActionConfig("echo hi", copySelection: true))])

    #expect(handler.handleEvent(keyEvent(f18, down: true)) == nil)
    #expect(handler.handleEvent(keyEvent(f18, down: true, autorepeat: true)) == nil)
    #expect(handler.handleEvent(keyEvent(f18, down: false)) == nil)

    #expect(recorded.calls == [ShellAction(command: "echo hi", copySelection: true)])
}

@Test func unmappedKeyPassesThrough() {
    let (handler, recorded) = makeKeyHandler([keyMapping(f18, shellActionConfig("echo hi"))])
    let copy = keyEvent(8, down: true)

    #expect(handler.handleEvent(copy) === copy)
    #expect(recorded.calls.isEmpty)
}

@Test func passthroughKeyMappingLeavesEventAlone() {
    let passthrough = Config.ActionConfig(type: "passthrough", keyCode: nil, modifiers: nil, mouseButton: nil)
    let (handler, _) = makeKeyHandler([keyMapping(f18, passthrough)])
    let event = keyEvent(f18, down: true)

    #expect(handler.handleEvent(event) === event)
}

@Test func keyMappingWithMouseActionIsSkipped() {
    let mouse = Config.ActionConfig(type: "mouse", keyCode: nil, modifiers: nil, mouseButton: 1)
    let (handler, _) = makeKeyHandler([keyMapping(f18, mouse)])
    let event = keyEvent(f18, down: true)

    #expect(!handler.hasKeyMappings)
    #expect(handler.handleEvent(event) === event)
}

@Test func keyMappingWithoutCommandIsSkipped() {
    let (handler, recorded) = makeKeyHandler([keyMapping(f18, shellActionConfig(nil))])
    let event = keyEvent(f18, down: true)

    #expect(!handler.hasKeyMappings)
    #expect(handler.handleEvent(event) === event)
    #expect(recorded.calls.isEmpty)
}

@Test func hasKeyMappingsOnlyWhenConfigured() {
    #expect(!makeKeyHandler([]).0.hasKeyMappings)
    #expect(makeKeyHandler([keyMapping(f18, shellActionConfig("echo hi"))]).0.hasKeyMappings)
}

@Test func mappingDescriptionListsKeyMappings() {
    let (handler, _) = makeKeyHandler([keyMapping(f18, shellActionConfig("echo hi", copySelection: true))])

    #expect(handler.mappingDescription.contains("F18 -> Shell (with selection): echo hi"))
}

// MARK: - Review round 1

@Test func syntheticKeyEventPassesThroughEvenWhenMapped() {
    let keyCombo = Config.ActionConfig(type: "key", keyCode: f18, modifiers: ["control"], mouseButton: nil)
    let (handler, _) = makeKeyHandler([keyMapping(f18, keyCombo)])
    let synthetic = keyEvent(f18, down: true)
    synthetic.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)

    #expect(handler.handleEvent(synthetic) === synthetic)
}

@Test func syntheticEventNeverRunsShellMapping() {
    let (handler, recorded) = makeKeyHandler([keyMapping(8, shellActionConfig("echo hi"))])
    let syntheticCopy = keyEvent(8, down: true)
    syntheticCopy.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)

    #expect(handler.handleEvent(syntheticCopy) === syntheticCopy)
    #expect(recorded.calls.isEmpty)
}

@Test func syntheticKeyEventsCarryTheMarker() {
    let events = makeKeyComboEvents(key: f18, modifiers: .maskControl, source: nil)

    #expect(events.count == 2)
    #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == syntheticEventMarker })
}

@Test func runnerDeliversSelectionLargerThanArgMaxOnStdin() {
    let big = String(repeating: "x", count: 2 * 1024 * 1024)

    let output = runToCompletion("wc -c | tr -d ' '", selection: big)

    #expect(output == "2097152\n")
}

@Test func environmentOmitsOversizedSelection() {
    let big = String(repeating: "x", count: ShellCommandRunner.maxEnvironmentSelectionBytes + 1)
    let small = String(repeating: "x", count: ShellCommandRunner.maxEnvironmentSelectionBytes)

    #expect(ShellCommandRunner.environment(selection: big, base: [:])["MR_SELECTION"] == "")
    #expect(ShellCommandRunner.environment(selection: small, base: [:])["MR_SELECTION"] == small)
}

@Test func environmentDefaultsToUtf8Locale() {
    #expect(ShellCommandRunner.environment(selection: nil, base: [:])["LANG"] == "en_US.UTF-8")
}

@Test(arguments: ["LANG", "LC_ALL", "LC_CTYPE"])
func environmentKeepsExistingLocale(variable: String) {
    let env = ShellCommandRunner.environment(selection: nil, base: [variable: "de_DE.UTF-8"])

    #expect(env[variable] == "de_DE.UTF-8")
    #expect(variable == "LANG" || env["LANG"] == nil)
}

// MARK: - Responsibility

private typealias ResponsiblePidFunction = @convention(c) (pid_t) -> pid_t

private func responsiblePid(for pid: pid_t) -> pid_t? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
        return nil
    }
    return unsafeBitCast(symbol, to: ResponsiblePidFunction.self)(pid)
}

@Test func spawnedCommandIsResponsibleForItself() throws {
    let process = try #require(ShellCommandRunner.run("sleep 1", selection: nil))
    defer { process.waitUntilExit() }
    let child = process.processIdentifier

    let responsible = try #require(responsiblePid(for: child))

    #expect(responsible == child)
    #expect(responsible != responsiblePid(for: getpid()))
}

@Test func spawnedCommandGetsDefaultSigpipeAndReportsSignalExit() throws {
    let output = Pipe()
    let process = try #require(
        ShellCommandRunner.run("kill -PIPE $$; echo survived", selection: nil, standardOutput: output)
    )
    let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()

    #expect(printed == "")
    #expect(process.terminationStatus == 128 + SIGPIPE)
}

@Test func spawnedCommandDoesNotInheritOtherFileDescriptors() throws {
    let fd = open("/dev/null", O_RDONLY)
    try #require(fd >= 0)
    defer { close(fd) }

    let output = runToCompletion("[ -e /dev/fd/\(fd) ] && echo leaked || echo closed", selection: nil)

    #expect(output == "closed\n")
}

@Test func runnerRefusesWhenDisclaimIsUnavailable() {
    #expect(ShellCommandRunner.run("echo hi", selection: nil, disclaimResponsibility: nil) == nil)
}

@Test func runnerRefusesWhenDisclaimFails() {
    let failing: ShellCommandRunner.DisclaimFunction = { _, _ in 1 }

    #expect(ShellCommandRunner.run("echo hi", selection: nil, disclaimResponsibility: failing) == nil)
}

@Test func systemProvidesDisclaim() {
    #expect(ShellCommandRunner.systemDisclaimResponsibility != nil)
}
