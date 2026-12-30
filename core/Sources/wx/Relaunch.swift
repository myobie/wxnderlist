import Foundation

/// The program file a long `wx watch` runs from. An app update puts a new one in its place while the old one keeps
/// running, so the watch looks at the file now and then and carries on as the new one: the same process, with the
/// same arguments and output, so whatever waits for it notices nothing.
struct ProgramFile {
    struct Identity: Equatable {
        var file: UInt64
        var size: UInt64
        var changed: Date
    }

    /// As it was started: a link on the PATH stays the link, and is followed again at each look.
    let path: String
    let running: Identity
    /// A new file, seen once: it may still be being written.
    private var seen: Identity?

    init?(path: String?) {
        guard let path, let now = Self.identity(path) else { return nil }
        self.path = path
        running = now
    }

    static func identity(_ path: String) -> Identity? {
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let a = try? FileManager.default.attributesOfItem(atPath: file), let changed = a[.modificationDate] as? Date,
              let number = (a[.systemFileNumber] as? NSNumber)?.uint64Value, let size = (a[.size] as? NSNumber)?.uint64Value else { return nil }
        return Identity(file: number, size: size, changed: changed)
    }

    /// Whether another file is there now, the same at two looks in a row.
    mutating func isReplaced() -> Bool {
        guard let now = Self.identity(path), now != running else {
            seen = nil
            return false
        }
        guard seen == now else {
            seen = now
            return false
        }
        return true
    }

    /// Whether the file there runs at all (one that hasn't answered in `limit` seconds doesn't).
    func works(limit: TimeInterval = 10) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationReason == .exit && $0.terminationStatus == 0) }
            do {
                try process.run()
                let pid = process.processIdentifier
                DispatchQueue.global().asyncAfter(deadline: .now() + limit) { if process.isRunning { kill(pid, SIGKILL) } }
            } catch {
                process.terminationHandler = nil
                done.resume(returning: false)
            }
        }
    }

    /// Becomes the file at `path`. Comes back only if that fails, with why (an errno).
    func become(_ arguments: [String] = CommandLine.arguments) -> Int32 {
        // Only stdin, stdout and stderr go along; the store's files and the socket close.
        for fd in 3..<min(getdtablesize(), 4096) { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        // A worker thread holds signals back, and the new program would inherit that: Ctrl-C and kill have to work.
        var none = sigset_t(), old = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, &old)
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        execv(path, &argv)
        let why = errno
        pthread_sigmask(SIG_SETMASK, &old, nil)
        for a in argv { free(a) }
        return why
    }

    /// The file this process was started from.
    static var current: String? {
        #if canImport(Darwin)
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return String(cString: buffer)
        #else
        // /proc/self/exe has followed the links already, so the name it was called by comes first.
        return called(CommandLine.arguments.first ?? "", in: ProcessInfo.processInfo.environment["PATH"] ?? "")
            ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"))
        #endif
    }

    /// The program a shell runs for this name: a path as it is, else the first on the PATH.
    static func called(_ name: String, in path: String) -> String? {
        guard !name.isEmpty else { return nil }
        let folders = name.contains("/") ? [] : path.split(separator: ":").map(String.init)
        let files = name.contains("/") ? [URL(fileURLWithPath: name).path] : folders.map { "\($0)/\(name)" }
        return files.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
