import Darwin
import Foundation

final class SpawnedCommand {
    let processIdentifier: pid_t
    private let exited = DispatchSemaphore(value: 0)
    private(set) var terminationStatus: Int32 = 0

    init(processIdentifier: pid_t) {
        self.processIdentifier = processIdentifier
    }

    func waitUntilExit() {
        exited.wait()
        exited.signal()
    }

    fileprivate func finish(status: Int32) {
        terminationStatus = status
        exited.signal()
    }
}

enum ShellCommandRunner {
    static let shellPath = "/bin/zsh"
    static let extraPath = "/opt/homebrew/bin:/usr/local/bin"
    static let selectionVariable = "MR_SELECTION"
    static let maxEnvironmentSelectionBytes = 128 * 1024

    typealias DisclaimFunction = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    /// Private libquarantine call that makes the child responsible for itself, so it does not act with
    /// this daemon's privacy (TCC) grants such as Accessibility. Terminals and Chromium use the same call.
    static let systemDisclaimResponsibility: DisclaimFunction? = {
        let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(defaultHandle, "responsibility_spawnattrs_setdisclaim") else {
            return nil
        }
        return unsafeBitCast(symbol, to: DisclaimFunction.self)
    }()

    private static let ignoreSigpipe: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    @discardableResult
    static func run(
        _ command: String,
        selection: String?,
        standardOutput: Pipe? = nil,
        disclaimResponsibility: DisclaimFunction? = systemDisclaimResponsibility
    ) -> SpawnedCommand? {
        _ = ignoreSigpipe

        guard let disclaimResponsibility else {
            print("Refusing to run shell command: responsibility disclaim is unavailable on this system")
            return nil
        }

        var stdinFds: [Int32] = [-1, -1]
        guard pipe(&stdinFds) == 0 else {
            print("Failed to run shell command '\(command)': pipe failed (errno \(errno))")
            return nil
        }
        let stdinRead = stdinFds[0]
        let stdinWrite = stdinFds[1]

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }

        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        var noBlockedSignals = sigset_t()
        sigemptyset(&noBlockedSignals)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        posix_spawnattr_setsigmask(&attributes, &noBlockedSignals)
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        )

        guard disclaimResponsibility(&attributes, 1) == 0 else {
            print("Refusing to run shell command: responsibility disclaim failed")
            close(stdinRead)
            close(stdinWrite)
            return nil
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, stdinRead, STDIN_FILENO)
        if let standardOutput {
            posix_spawn_file_actions_adddup2(&fileActions, standardOutput.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        } else {
            posix_spawn_file_actions_addinherit_np(&fileActions, STDOUT_FILENO)
        }
        posix_spawn_file_actions_addinherit_np(&fileActions, STDERR_FILENO)

        let arguments = [shellPath, "-c", command]
        let environmentEntries = environment(selection: selection).map { "\($0.key)=\($0.value)" }

        var pid: pid_t = 0
        let spawnResult = withCStringArray(arguments) { argv in
            withCStringArray(environmentEntries) { envp in
                posix_spawn(&pid, shellPath, &fileActions, &attributes, argv, envp)
            }
        }

        close(stdinRead)
        if let standardOutput {
            try? standardOutput.fileHandleForWriting.close()
        }

        guard spawnResult == 0 else {
            print("Failed to run shell command '\(command)': \(String(cString: strerror(spawnResult)))")
            close(stdinWrite)
            return nil
        }

        let spawned = SpawnedCommand(processIdentifier: pid)
        DispatchQueue.global(qos: .utility).async {
            let status = waitForExit(pid)
            if status != 0 {
                print("Shell command exited with status \(status): \(command)")
            }
            spawned.finish(status: status)
        }

        let input = Data((selection ?? "").utf8)
        let writer = FileHandle(fileDescriptor: stdinWrite, closeOnDealloc: true)
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: input)
            try? writer.close()
        }

        return spawned
    }

    static func environment(
        selection: String?,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        let path = env["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(extraPath):\(path)"
        let selection = selection ?? ""
        env[selectionVariable] = selection.utf8.count <= maxEnvironmentSelectionBytes ? selection : ""
        if env["LANG"] == nil && env["LC_ALL"] == nil && env["LC_CTYPE"] == nil {
            env["LANG"] = "en_US.UTF-8"
        }
        return env
    }

    /// Exit code for a normal exit, 128 + signal number for a signal, as shells report it.
    private static func waitForExit(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR {
                return -1
            }
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    private static func withCStringArray<R>(
        _ strings: [String],
        _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
    ) -> R {
        var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
        pointers.append(nil)
        defer { pointers.forEach { free($0) } }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}
