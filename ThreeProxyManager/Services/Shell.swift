import Foundation

/// Result of one external command.
struct CommandResult: Sendable {
    var status: Int32
    var standardOutput: String
    var standardError: String

    var succeeded: Bool { status == 0 }

    /// stderr when the command failed, stdout otherwise — what you want to show a user.
    var message: String {
        let error = standardError.trimmed
        if !error.isEmpty { return error }
        return standardOutput.trimmed
    }
}

enum ShellError: LocalizedError {
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let reason): "Не удалось запустить процесс: \(reason)"
        }
    }
}

/// Thin wrapper around `Process` for the short-lived commands this app runs
/// (`launchctl`, `pgrep`, `3proxy --help`). Output is read after the process exits,
/// which is safe here because none of these commands produce more than a few kilobytes.
enum Shell {
    static func run(_ executable: String, _ arguments: [String] = [],
                    timeout: TimeInterval = 20) async -> Result<CommandResult, Error> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSynchronously(executable, arguments, timeout: timeout))
            }
        }
    }

    static func runSynchronously(_ executable: String, _ arguments: [String] = [],
                                 timeout: TimeInterval = 20) -> Result<CommandResult, Error> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .failure(ShellError.launchFailed(error.localizedDescription))
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            usleep(20_000)
        }
        if process.isRunning {
            process.terminate()
            usleep(200_000)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }

        let output = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
        let errorOutput = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()

        return .success(CommandResult(
            status: process.terminationStatus,
            standardOutput: String(decoding: output),
            standardError: String(decoding: errorOutput)
        ))
    }
}

extension String {
    init(decoding data: Data) {
        self = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }
}
