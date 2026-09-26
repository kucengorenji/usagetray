import Foundation

/// A shell command of the user's own, run on a shelf's files — Dropover's
/// custom scripts (Tip #14). `"$@"` is the files; so is `$DROPSINI_FILES`,
/// one path per line.
struct CustomAction: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var command: String
}

enum CustomActions {
    static let key = "customActions"

    static var all: [CustomAction] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([CustomAction].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    enum Failure: Error, Equatable {
        case exited(status: Int32, message: String)
        case timedOut
        case couldNotStart(String)
    }

    /// Long enough for a real conversion or upload, short enough that a
    /// command waiting on input doesn't hang around forever.
    static let timeout: TimeInterval = 120

    /// Runs `action` in a login shell, so what's on the user's own PATH —
    /// Homebrew's tools, say — is found the way it is in Terminal. The
    /// result is the first line the command printed, if any; `completion`
    /// runs on the main queue.
    static func run(
        _ action: CustomAction,
        on paths: [String],
        timeout: TimeInterval = timeout,
        completion: @escaping (Result<String, Failure>) -> Void
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-c", action.command, "dropsini"] + paths
        var environment = ProcessInfo.processInfo.environment
        environment["DROPSINI_FILES"] = paths.joined(separator: "\n")
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice

        // Collected as it arrives rather than read to the end: a command that
        // leaves something running in the background holds the pipe open
        // after it exits, and reading to EOF would wait for that forever.
        let collected = CommandOutput()
        output.fileHandleForReading.readabilityHandler = { collected.appendOutput($0.availableData) }
        errors.fileHandleForReading.readabilityHandler = { collected.appendErrors($0.availableData) }

        let deadline = DispatchWorkItem { [weak process] in
            guard let process, process.isRunning else { return }
            collected.markTimedOut()
            process.terminate()
        }

        process.terminationHandler = { process in
            deadline.cancel()
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            // A quick command can exit before its last output has been
            // delivered to the handlers; whatever is still in the pipe is
            // read now, without waiting on anything left holding it open.
            collected.appendOutput(drain(output.fileHandleForReading))
            collected.appendErrors(drain(errors.fileHandleForReading))
            let result: Result<String, Failure> = if collected.timedOut {
                .failure(.timedOut)
            } else if process.terminationStatus == 0 {
                .success(firstLine(collected.output))
            } else {
                .failure(.exited(status: process.terminationStatus, message: firstLine(collected.errors)))
            }
            DispatchQueue.main.async { completion(result) }
        }

        do {
            try process.run()
        } catch {
            completion(.failure(.couldNotStart(error.localizedDescription)))
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
    }

    private static func drain(_ handle: FileHandle) -> Data {
        let descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private static func firstLine(_ data: Data) -> String {
        (String(bytes: data, encoding: .utf8) ?? "")
            .split(whereSeparator: \.isNewline)
            .first
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

/// What a command printed, gathered from the pipes' own queues.
private final class CommandOutput {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()
    private var didTimeOut = false

    func appendOutput(_ data: Data) {
        lock.lock()
        out.append(data)
        lock.unlock()
    }

    func appendErrors(_ data: Data) {
        lock.lock()
        err.append(data)
        lock.unlock()
    }

    func markTimedOut() {
        lock.lock()
        didTimeOut = true
        lock.unlock()
    }

    var output: Data {
        lock.lock()
        defer { lock.unlock() }
        return out
    }

    var errors: Data {
        lock.lock()
        defer { lock.unlock() }
        return err
    }

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didTimeOut
    }
}
