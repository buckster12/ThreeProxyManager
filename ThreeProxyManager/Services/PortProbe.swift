import Darwin
import Foundation

/// Answers "is something actually listening there?" — the only check that proves the
/// proxy is usable, as opposed to launchd claiming the job is alive.
enum PortProbe {
    static func isListening(host: String, port: Int, timeout: TimeInterval = 0.4) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: probe(host: host, port: port, timeout: timeout))
            }
        }
    }

    /// Кто слушает порт: pid и полная командная строка.
    struct Holder: Equatable, Sendable {
        var pid: Int32
        var command: String

        /// `3proxy (pid 123)` — то, что можно показать человеку.
        var summary: String {
            let executable = command.split(separator: " ").first.map(String.init) ?? command
            let name = (executable as NSString).lastPathComponent
            return "\(name.isEmpty ? "неизвестный процесс" : name) (pid \(pid))"
        }
    }

    /// Находит процесс, занявший порт. `lsof` видит только процессы этого пользователя,
    /// поэтому для чужого (системного) слушателя ответ — nil, хотя порт занят.
    static func holder(of port: Int) async -> Holder? {
        guard case .success(let found) = await Shell.run(
            "/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fp"], timeout: 5),
            let pid = parseLsofPID(found.standardOutput)
        else { return nil }
        var command = ""
        if case .success(let ps) = await Shell.run("/bin/ps", ["-o", "command=", "-p", String(pid)], timeout: 5) {
            command = ps.standardOutput.trimmed
        }
        return Holder(pid: pid, command: command)
    }

    /// `lsof -F p` печатает `p<pid>` на строку.
    static func parseLsofPID(_ output: String) -> Int32? {
        output.split(whereSeparator: \.isNewline)
            .lazy
            .compactMap { line -> Int32? in
                guard line.first == "p" else { return nil }
                return Int32(line.dropFirst())
            }
            .first
    }

    static func probe(host: String, port: Int, timeout: TimeInterval) -> Bool {
        let target = host.isEmpty || host == "*" || host == "0.0.0.0" ? "127.0.0.1" : host
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: IPPROTO_TCP, ai_addrlen: 0,
                             ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(target, String(port), &hints, &list) == 0, let first = list else { return false }
        defer { freeaddrinfo(list) }

        var candidate: UnsafeMutablePointer<addrinfo>? = first
        while let info = candidate {
            if connects(to: info.pointee, timeout: timeout) { return true }
            candidate = info.pointee.ai_next
        }
        return false
    }

    private static func connects(to info: addrinfo, timeout: TimeInterval) -> Bool {
        let descriptor = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }

        let flags = fcntl(descriptor, F_GETFL, 0)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)

        let status = connect(descriptor, info.ai_addr, info.ai_addrlen)
        if status == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var writeSet = fd_set()
        fdZero(&writeSet)
        fdSet(descriptor, &writeSet)
        var deadline = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        guard select(descriptor + 1, nil, &writeSet, nil, &deadline) > 0 else { return false }

        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else { return false }
        return socketError == 0
    }

    // `fd_set` has no Swift-friendly API, so poke the bitmap directly.
    private static func fdZero(_ set: inout fd_set) {
        withUnsafeMutableBytes(of: &set.fds_bits) { _ = $0.initializeMemory(as: UInt8.self, repeating: 0) }
    }

    private static func fdSet(_ descriptor: Int32, _ set: inout fd_set) {
        let bitsPerWord = Int32(MemoryLayout<Int32>.size * 8)
        let word = Int(descriptor / bitsPerWord)
        let bit = descriptor % bitsPerWord
        withUnsafeMutablePointer(to: &set.fds_bits) { pointer in
            let words = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: Int32.self)
            words[word] |= Int32(1 << bit)
        }
    }
}
