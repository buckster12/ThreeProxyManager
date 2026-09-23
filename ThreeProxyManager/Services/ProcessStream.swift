import Foundation

/// One line of output, or the exit status, of a long-running external command.
enum ProcessEvent: Sendable {
    case line(String)
    case exit(Int32)
}

/// Runs one external command and streams its output line by line.
///
/// `Shell` buffers everything and reads it after the process exits, which is right for
/// `launchctl` and wrong for a minute-long compile: the log has to reach the UI while it
/// happens, and a `waitUntilExit()` that runs before the read deadlocks as soon as the pipe
/// buffer fills. Here the reader drains to EOF first and only then waits.
///
/// Nothing but the pid crosses a thread boundary — `Process` is not `Sendable`, so the one
/// created below never leaves the thread that owns it.
enum ProcessStream {
    /// A deliberately small environment for builds. The user's `PATH`, `CC`, `CFLAGS` and
    /// `MAKEFLAGS` must not steer a compile the app takes responsibility for.
    static let buildEnvironment: [String: String] = [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": NSHomeDirectory(),
        "LC_ALL": "C",
    ]

    static func run(_ executable: String,
                    _ arguments: [String] = [],
                    currentDirectory: URL? = nil,
                    environment: [String: String] = buildEnvironment)
    -> AsyncThrowingStream<ProcessEvent, Error> {
        AsyncThrowingStream { continuation in
            let pid = PIDBox()

            let thread = Thread {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.currentDirectoryURL = currentDirectory
                process.environment = environment
                // One pipe for both streams: interleaved is how a build log should read, and
                // it removes the "drained stdout, forgot stderr" deadlock entirely.
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.finish(throwing: ShellError.launchFailed(error.localizedDescription))
                    return
                }
                pid.value = process.processIdentifier

                let handle = pipe.fileHandleForReading
                var pending = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    pending.append(chunk)
                    while let newline = pending.firstIndex(of: 0x0A) {
                        let line = pending[pending.startIndex..<newline]
                        pending.removeSubrange(pending.startIndex...newline)
                        continuation.yield(.line(String(decoding: Data(line))))
                    }
                }
                // A compiler's last diagnostic often arrives without a trailing newline.
                if !pending.isEmpty {
                    continuation.yield(.line(String(decoding: pending)))
                }

                process.waitUntilExit()
                pid.value = 0
                continuation.yield(.exit(process.terminationStatus))
                continuation.finish()
            }
            thread.stackSize = 512 * 1024
            thread.start()

            continuation.onTermination = { reason in
                guard case .cancelled = reason else { return }
                let running = pid.value
                guard running > 0 else { return }
                Thread.detachNewThread { terminateTree(pid: running) }
            }
        }
    }

    /// Signals a process **and its descendants**. Killing `make` alone leaves the `clang` it
    /// spawned compiling into a directory that is about to be deleted.
    static func terminateTree(pid: Int32) {
        for target in descendants(of: pid).reversed() + [pid] {
            kill(target, SIGTERM)
        }
        usleep(400_000)
        for target in descendants(of: pid).reversed() + [pid] {
            kill(target, SIGKILL)
        }
    }

    /// Depth-first list of child pids, parents before children.
    private static func descendants(of pid: Int32, depth: Int = 0) -> [Int32] {
        guard depth < 8 else { return [] }
        guard case .success(let result) = Shell.runSynchronously("/usr/bin/pgrep", ["-P", "\(pid)"], timeout: 3),
              result.succeeded
        else { return [] }
        let children = result.standardOutput
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32(String($0).trimmed) }
        return children.flatMap { [$0] + descendants(of: $0, depth: depth + 1) }
    }
}

/// A pid shared between the reader thread and the stream's cancellation handler.
/// `Int32` is all that crosses, so the lock guards a value type and nothing else.
private final class PIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int32 = 0

    var value: Int32 {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
