#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

#if os(Linux)
// accept4 is a GNU extension the Swift Glibc overlay does not expose.
@_silgen_name("accept4")
private func linuxAccept(
    _ descriptor: Int32, _ address: UnsafeMutablePointer<sockaddr>?,
    _ length: UnsafeMutablePointer<socklen_t>?, _ flags: Int32
) -> Int32
#endif

/// The process, signal, socket and file calls Playhouse makes below Foundation, in one place for
/// both C libraries: Darwin on macOS and Glibc on Linux. Code outside this file doesn't import
/// either or qualify a call with `Darwin.`; it calls `POSIX`. The calls whose answer only one
/// kernel gives (libproc's process table, `LOCAL_PEERPID`) are written here once per platform.
package enum POSIX {
    #if os(Linux)
    // Linux branch of POSIX, for the privileged package helper.
    package static var isEffectiveRoot: Bool { Glibc.geteuid() == 0 }

    #endif

    package static func openOwnedRegularFile(_ url: URL, owner: UInt32? = nil) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        return try checkedRegularFile(descriptor, owner: owner ?? geteuid(), singleLink: false)
    }

    /// Open the assigned staging leaf without following links in the managed directory.
    package static func openArtifactStagingFile(_ url: URL) throws -> FileHandle {
        let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw posixError() }
        defer { close(directory) }
        let descriptor = openat(directory, url.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        return try checkedRegularFile(descriptor, owner: geteuid(), singleLink: true)
    }

    private static func checkedRegularFile(_ descriptor: Int32, owner: UInt32, singleLink: Bool) throws -> FileHandle {
        guard descriptor >= 0 else { throw posixError() }
        var information = stat()
        guard fstat(descriptor, &information) == 0 else {
            let error = posixError()
            _ = close(descriptor)
            throw error
        }
        guard (information.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), information.st_uid == owner,
              !singleLink || information.st_nlink == 1 else {
            _ = close(descriptor)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    #if os(Linux)
    package static func readLaunchAcknowledgement(timeout: Duration) throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let milliseconds = max(1, remaining.seconds * 1_000 + remaining.attoseconds / 1_000_000_000_000_000)
            var source = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = Glibc.poll(&source, 1, Int32(clamping: milliseconds))
            if ready == 0 { return false }
            if ready < 0 {
                if errno == EINTR { continue }
                throw posixError()
            }
            var ack: UInt8 = 0
            let size = Glibc.read(STDIN_FILENO, &ack, 1)
            if size < 0 && errno == EINTR { continue }
            return size == 1 && ack == 1
        }
        return false
    }


    package static func ignoreBrokenInstallerPipes() {
        _ = Glibc.signal(SIGPIPE, SIG_IGN)
    }

    package static func terminateMatchingProcess(_ pid: Int32, started: Int64, force: Bool = false) -> Bool {
        typealias OpenPID = @convention(c) (pid_t, UInt32) -> Int32
        typealias SendPIDSignal = @convention(c) (Int32, Int32, UnsafeRawPointer?, UInt32) -> Int32
        guard let open = dlsym(nil, "pidfd_open"), let send = dlsym(nil, "pidfd_send_signal") else { return false }
        let openPID = unsafeBitCast(open, to: OpenPID.self)
        let sendPIDSignal = unsafeBitCast(send, to: SendPIDSignal.self)
        let descriptor = openPID(pid, 0)
        guard descriptor >= 0 else { return errno == ESRCH }
        defer { _ = Glibc.close(descriptor) }
        guard processStartMicroseconds(pid: pid) == started else { return false }
        return sendPIDSignal(descriptor, force ? SIGKILL : SIGTERM, nil, 0) == 0 || errno == ESRCH
    }
    #endif

    /// The calling thread's last C library error.
    package static var errorNumber: Int32 { errno }

    package static func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    // MARK: C library calls, named as in C

#if canImport(Darwin)
    @discardableResult package static func close(_ descriptor: Int32) -> Int32 { Darwin.close(descriptor) }
    @discardableResult package static func chmod(_ path: String, _ mode: mode_t) -> Int32 { Darwin.chmod(path, mode) }
    @discardableResult package static func fcntl(_ descriptor: Int32, _ command: Int32) -> Int32 { Darwin.fcntl(descriptor, command) }
    @discardableResult package static func fcntl(_ descriptor: Int32, _ command: Int32, _ value: Int32) -> Int32 { Darwin.fcntl(descriptor, command, value) }
    @discardableResult package static func fcntl(_ descriptor: Int32, _ command: Int32, _ pointer: UnsafeMutableRawPointer) -> Int32 { Darwin.fcntl(descriptor, command, pointer) }
    @discardableResult package static func open(_ path: String, _ flags: Int32) -> Int32 { Darwin.open(path, flags) }
    @discardableResult package static func open(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 { Darwin.open(path, flags, mode) }
    @discardableResult package static func read(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int { Darwin.read(descriptor, buffer, count) }
    @discardableResult package static func write(_ descriptor: Int32, _ buffer: UnsafeRawPointer?, _ count: Int) -> Int { Darwin.write(descriptor, buffer, count) }
    @discardableResult package static func kill(_ pid: pid_t, _ signal: Int32) -> Int32 { Darwin.kill(pid, signal) }
    @discardableResult package static func shutdown(_ descriptor: Int32, _ how: Int32) -> Int32 { Darwin.shutdown(descriptor, how) }
    @discardableResult package static func setsockopt(_ descriptor: Int32, _ level: Int32, _ option: Int32, _ value: UnsafeRawPointer?, _ length: socklen_t) -> Int32 { Darwin.setsockopt(descriptor, level, option, value, length) }
    @discardableResult package static func connect(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>?, _ length: socklen_t) -> Int32 { Darwin.connect(descriptor, address, length) }
    @discardableResult package static func bind(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>?, _ length: socklen_t) -> Int32 { Darwin.bind(descriptor, address, length) }
    @discardableResult package static func listen(_ descriptor: Int32, _ backlog: Int32) -> Int32 { Darwin.listen(descriptor, backlog) }
    @discardableResult package static func accept(_ descriptor: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ length: UnsafeMutablePointer<socklen_t>?) -> Int32 { Darwin.accept(descriptor, address, length) }
#else
    @discardableResult package static func close(_ descriptor: Int32) -> Int32 { Glibc.close(descriptor) }
    @discardableResult package static func chmod(_ path: String, _ mode: mode_t) -> Int32 { Glibc.chmod(path, mode) }
    @discardableResult package static func fcntl(_ descriptor: Int32, _ command: Int32) -> Int32 { Glibc.fcntl(descriptor, command) }
    @discardableResult package static func fcntl(_ descriptor: Int32, _ command: Int32, _ value: Int32) -> Int32 { Glibc.fcntl(descriptor, command, value) }
    @discardableResult package static func fcntl(_ descriptor: Int32, _ command: Int32, _ pointer: UnsafeMutableRawPointer) -> Int32 { Glibc.fcntl(descriptor, command, pointer) }
    @discardableResult package static func open(_ path: String, _ flags: Int32) -> Int32 { Glibc.open(path, flags) }
    @discardableResult package static func open(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 { Glibc.open(path, flags, mode) }
    @discardableResult package static func read(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int { Glibc.read(descriptor, buffer, count) }
    @discardableResult package static func write(_ descriptor: Int32, _ buffer: UnsafeRawPointer?, _ count: Int) -> Int { Glibc.write(descriptor, buffer, count) }
    @discardableResult package static func kill(_ pid: pid_t, _ signal: Int32) -> Int32 { Glibc.kill(pid, signal) }
    @discardableResult package static func shutdown(_ descriptor: Int32, _ how: Int32) -> Int32 { Glibc.shutdown(descriptor, how) }
    @discardableResult package static func setsockopt(_ descriptor: Int32, _ level: Int32, _ option: Int32, _ value: UnsafeRawPointer?, _ length: socklen_t) -> Int32 { Glibc.setsockopt(descriptor, level, option, value, length) }
    @discardableResult package static func connect(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>?, _ length: socklen_t) -> Int32 { Glibc.connect(descriptor, address, length) }
    @discardableResult package static func bind(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>?, _ length: socklen_t) -> Int32 { Glibc.bind(descriptor, address, length) }
    @discardableResult package static func listen(_ descriptor: Int32, _ backlog: Int32) -> Int32 { Glibc.listen(descriptor, backlog) }
    @discardableResult package static func accept(_ descriptor: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ length: UnsafeMutablePointer<socklen_t>?) -> Int32 {
        linuxAccept(descriptor, address, length, Int32(SOCK_CLOEXEC.rawValue))
    }
#endif

    // MARK: Files

    /// `path` with every symbolic link resolved, `/private` included, which Foundation's
    /// `resolvingSymlinksInPath` drops. Nil when nothing exists there.
    package static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    package static func isSymbolicLink(_ path: String) -> Bool {
        var metadata = stat()
        return lstat(path, &metadata) == 0 && metadata.st_mode & S_IFMT == S_IFLNK
    }

    #if os(Linux)
    /// What changes whenever the file at `path` is written, replaced or removed: its device,
    /// inode, size and modification and status-change times. Nil while it doesn't exist.
    package static func changeStamp(_ path: String) -> [Int]? {
        var metadata = stat()
        guard stat(path, &metadata) == 0 else { return nil }
        return [Int(metadata.st_dev), Int(metadata.st_ino), Int(metadata.st_size),
                Int(metadata.st_mtim.tv_sec), Int(metadata.st_mtim.tv_nsec),
                Int(metadata.st_ctim.tv_sec), Int(metadata.st_ctim.tv_nsec)]
    }
    #endif

    /// Runs `body` while holding an exclusive `fcntl` lock on the file at `path`, waiting for it.
    /// The kernel releases the lock if the process dies, so a leftover file never blocks anyone.
    package static func withExclusiveFileLock<T>(at path: String, _ body: () throws -> T) throws -> T {
        let held = try acquireExclusiveFileLock(at: path)
        defer { try? held.close() }
        return try body()
    }

    package static func acquireExclusiveFileLock(at path: String, timeout: Duration? = nil) throws -> FileHandle {
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw posixError() }
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        if let timeout {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if fcntl(descriptor, F_SETLK, &lock) == 0 {
                    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                }
                let failure = errno
                guard failure == EACCES || failure == EAGAIN || failure == EINTR else {
                    _ = close(descriptor)
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
                }
                Thread.sleep(forTimeInterval: 0.04)
            }
            _ = close(descriptor)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))
        }
        guard fcntl(descriptor, F_SETLKW, &lock) == 0 else {
            let error = posixError()
            _ = close(descriptor)
            throw error
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Renames `source` to `destination` in one step. Unlike `FileManager.moveItem`, it never
    /// falls back to copying: across volumes it fails with EXDEV.
    package static func rename(_ source: String, _ destination: String) throws {
        #if canImport(Darwin)
        let result = Darwin.rename(source, destination)
        #else
        let result = Glibc.rename(source, destination)
        #endif
        guard result == 0 else { throw posixError() }
    }

    /// Exchanges two paths atomically. False when this platform can't, or either is missing.
    package static func swapFiles(_ source: String, _ destination: String) -> Bool {
        #if canImport(Darwin)
        let renameSwap: UInt32 = 0x0000_0002 // RENAME_SWAP
        return renamex_np(source, destination, renameSwap) == 0
        #else
        // renameat2's RENAME_EXCHANGE, which Glibc declares only with _GNU_SOURCE.
        return false
        #endif
    }

    /// Whether the file at `path` carries the extended attribute `name`.
    package static func hasExtendedAttribute(_ path: String, _ name: String) -> Bool {
        #if canImport(Darwin)
        return getxattr(path, name, nil, 0, 0, 0) >= 0
        #else
        // Linux has no quarantine attribute, the only one Playhouse asks about.
        return false
        #endif
    }

    /// Stops writes to a closed pipe from raising SIGPIPE on this descriptor, so they fail
    /// with EPIPE instead. Linux has no per-descriptor switch; there the process ignores SIGPIPE.
    package static func disableSIGPIPE(onFile descriptor: Int32) {
        #if canImport(Darwin)
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
        #endif
    }

    // MARK: Sockets

    /// A new Unix-domain stream socket.
    package static func unixStreamSocket() -> Int32 {
        #if canImport(Darwin)
        return socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        return socket(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
        #endif
    }

    /// The same as `disableSIGPIPE(onFile:)`, for a socket.
    package static func disableSIGPIPE(onSocket descriptor: Int32) {
        #if canImport(Darwin)
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// The process at the other end of a connected Unix-domain socket.
    package static func peerProcessID(ofSocket descriptor: Int32) -> pid_t? {
        #if canImport(Darwin)
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
        #else
        // SO_PEERCRED (17) fills a `struct ucred { pid_t pid; uid_t uid; gid_t gid; }`, both of
        // which Glibc declares only with _GNU_SOURCE.
        var credentials: (pid: pid_t, uid: uid_t, gid: gid_t) = (0, 0, 0)
        var size = socklen_t(MemoryLayout<(pid_t, uid_t, gid_t)>.size)
        guard getsockopt(descriptor, SOL_SOCKET, 17, &credentials, &size) == 0, credentials.pid > 0 else { return nil }
        return credentials.pid
        #endif
    }

    #if os(Linux)
    /// A normal client shares the daemon's desktop sandbox context. A separately
    /// confined client can still reach the socket, but only for board requests.
    package static func peerMatchesDaemonDesktopContext(_ pid: pid_t) -> Bool {
        let files = FileManager.default
        let peer = "/proc/\(pid)"
        for suffix in ["ns/mnt", "ns/user"] {
            guard let local = try? files.destinationOfSymbolicLink(atPath: "/proc/self/\(suffix)"),
                  let other = try? files.destinationOfSymbolicLink(atPath: "\(peer)/\(suffix)"),
                  local == other else { return false }
        }
        guard let localLabel = try? Data(contentsOf: URL(fileURLWithPath: "/proc/self/attr/current")),
              let peerLabel = try? Data(contentsOf: URL(fileURLWithPath: "\(peer)/attr/current")),
              localLabel == peerLabel,
              let localStatus = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8),
              let peerStatus = try? String(contentsOfFile: "\(peer)/status", encoding: .utf8) else {
            return false
        }
        let restrictionKeys: Set<Substring> = ["NoNewPrivs", "Seccomp", "Seccomp_filters"]
        func restrictions(_ status: String) -> [Substring: Substring] {
            var result: [Substring: Substring] = [:]
            for line in status.split(separator: "\n") {
                let fields = line.split(separator: ":", maxSplits: 1)
                guard fields.count == 2, restrictionKeys.contains(fields[0]) else { continue }
                result[fields[0]] = fields[1].drop(while: \.isWhitespace)
            }
            return result
        }
        let localRestrictions = restrictions(localStatus)
        let peerRestrictions = restrictions(peerStatus)
        return peerRestrictions.count == restrictionKeys.count &&
            peerRestrictions["NoNewPrivs"] == "0" && peerRestrictions == localRestrictions
    }
    #endif

    // MARK: Processes

    /// `posix_spawn`'s attribute and file-action objects: opaque pointers in Darwin, structs in Glibc.
    #if canImport(Darwin)
    package typealias SpawnAttributes = posix_spawnattr_t?
    package typealias SpawnFileActions = posix_spawn_file_actions_t?
    #else
    package typealias SpawnAttributes = posix_spawnattr_t
    package typealias SpawnFileActions = posix_spawn_file_actions_t
    #endif

    /// Storage for `posix_spawnattr_init` and `posix_spawn_file_actions_init` to fill.
    package static func spawnAttributes() -> SpawnAttributes {
        #if canImport(Darwin)
        nil
        #else
        posix_spawnattr_t()
        #endif
    }

    package static func spawnFileActions() -> SpawnFileActions {
        #if canImport(Darwin)
        nil
        #else
        posix_spawn_file_actions_t()
        #endif
    }

    /// `posix_spawn` flags for a child in its own session that inherits no descriptors beyond
    /// those its file actions set up.
    package static var detachedSpawnFlags: Int16 {
        #if canImport(Darwin)
        Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        #else
        // Glibc has no CLOEXEC_DEFAULT; Playhouse opens its descriptors close-on-exec.
        // POSIX_SPAWN_SETSID (0x80), which Glibc declares only with _GNU_SOURCE.
        Int16(0x80)
        #endif
    }

    /// Runs after the standard streams have been duplicated or opened. Darwin
    /// already closes inherited descriptors through its detached spawn flags.
    package static func closeInheritedAgentDescriptors(_ actions: inout SpawnFileActions) -> Int32 {
        #if os(Linux)
        posix_spawn_file_actions_addclosefrom_np(&actions, STDERR_FILENO + 1)
        #else
        0
        #endif
    }

    /// Converts a POSIX wait status to a conventional exit code.
    package static func waitForChildExitCode(_ pid: Int32) -> Int32? {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { return nil }
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    /// Gives a detached provider a clean mask instead of its launching dispatch thread's
    /// blocked signals. Keep SIGPIPE at the normal program default, unlike the daemon.
    package static func configureDetachedAgentSignals(_ attributes: inout SpawnAttributes) {
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, detachedSpawnFlags | Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
    }


    /// This process's executable.
    package static func currentExecutablePath() -> String? {
        #if canImport(Darwin)
        var size = UInt32(MAXPATHLEN)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return String(cString: buffer)
        #else
        return try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")
        #endif
    }

    /// Every process ID the kernel lists.
    package static func allProcessIDs() -> [pid_t] {
        #if canImport(Darwin)
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let actual = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return Array(pids.prefix(Int(max(0, actual))))
        #else
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap { pid_t($0) }
        #endif
    }

    /// Direct child process IDs of `pid`.
    package static func childProcessIDs(of pid: pid_t) -> [pid_t] {
        #if canImport(Darwin)
        let count = proc_listchildpids(pid, nil, 0)
        guard count > 0 else { return [] }
        var buffer = [pid_t](repeating: 0, count: Int(count))
        let bufferSize = Int32(count) * Int32(MemoryLayout<pid_t>.size)
        let actual = proc_listchildpids(pid, &buffer, bufferSize)
        guard actual > 0 else { return [] }
        return Array(buffer.prefix(Int(actual)))
        #else
        return allProcessIDs().filter { processSummary(pid: $0)?.parentPID == pid }
        #endif
    }

    /// What the kernel says about one live process.
    package struct ProcessSummary {
        package var parentPID: pid_t
        package var userID: uid_t
        /// When it started, as seconds and microseconds; with the pid it names one process
        /// even after the pid is reused.
        package var startSeconds: UInt64
        package var startMicroseconds: UInt64
        /// The short name (`p_name`), or the command when the name is empty.
        package var name: String
    }

    package static func processSummary(pid: pid_t) -> ProcessSummary? {
        #if canImport(Darwin)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let command = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ProcessSummary(
            parentPID: pid_t(bitPattern: info.pbi_ppid), userID: info.pbi_uid,
            startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec,
            name: name.isEmpty ? command : name
        )
        #else
        // /proc/<pid>/stat: "pid (comm) state ppid ... starttime(22nd field, clock ticks)".
        guard let line = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let nameStart = line.firstIndex(of: "("), let nameEnd = line.lastIndex(of: ")") else { return nil }
        let name = String(line[line.index(after: nameStart)..<nameEnd])
        let fields = line[line.index(after: nameEnd)...].split(separator: " ")
        guard fields.count > 19, let parent = pid_t(fields[1]), let ticks = UInt64(fields[19]) else { return nil }
        var metadata = stat()
        let userID: uid_t = lstat("/proc/\(pid)", &metadata) == 0 ? metadata.st_uid : uid_t.max
        let hertz = UInt64(max(1, sysconf(Int32(_SC_CLK_TCK))))
        return ProcessSummary(
            parentPID: parent, userID: userID, startSeconds: ticks / hertz,
            startMicroseconds: (ticks % hertz) * 1_000_000 / hertz, name: name
        )
        #endif
    }

    /// When the process started, in microseconds since 1970, or nil when there is none. With the
    /// pid it identifies one process across a reused pid; the value is stored, so it must stay
    /// the same for a process from one call (and one daemon) to the next.
    package static func processStartMicroseconds(pid: pid_t) -> Int64? {
        #if canImport(Darwin)
        guard let info = kinfo(pid: pid) else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec)
        #else
        guard let summary = processSummary(pid: pid) else { return nil }
        return Int64(summary.startSeconds) * 1_000_000 + Int64(summary.startMicroseconds)
        #endif
    }

    /// Whether `pid` has exited but not been reaped by its parent.
    package static func isZombie(pid: pid_t) -> Bool {
        #if canImport(Darwin)
        guard let info = kinfo(pid: pid) else { return false }
        return info.kp_proc.p_stat == SZOMB
        #else
        guard let line = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let nameEnd = line.lastIndex(of: ")") else { return false }
        return line[line.index(after: nameEnd)...].split(separator: " ").first == "Z"
        #endif
    }

    #if canImport(Darwin)
    private static func kinfo(pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    /// `proc_pid_rusage`'s `ri_user_time`/`ri_system_time` are raw Mach absolute
    /// time ticks, not pre-converted nanoseconds — on this machine (M2 Pro) the
    /// tick:nanosecond ratio is 125:3 (~41.7x), confirmed empirically against
    /// `ps`'s own %CPU/TIME accounting for a known 100%-busy process. Scaling by
    /// this ratio is required on every machine, since the ratio isn't 1:1 even
    /// on current Apple Silicon.
    private static let machTimebaseRatio: (numerator: UInt64, denominator: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()
    #endif

    /// Cumulative user+system CPU time `pid` has used since it started, in nanoseconds, or nil
    /// when it has exited or belongs to another user.
    package static func cumulativeCPUTimeNanoseconds(pid: pid_t) -> UInt64? {
        #if canImport(Darwin)
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePointer in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePointer)
            }
        }
        guard result == 0 else { return nil }
        let rawTicks = usage.ri_user_time + usage.ri_system_time
        return rawTicks * machTimebaseRatio.numerator / machTimebaseRatio.denominator
        #else
        // utime and stime, the 14th and 15th fields of /proc/<pid>/stat, in clock ticks.
        guard let line = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let nameEnd = line.lastIndex(of: ")") else { return nil }
        let fields = line[line.index(after: nameEnd)...].split(separator: " ")
        guard fields.count > 12, let user = UInt64(fields[11]), let system = UInt64(fields[12]) else { return nil }
        let hertz = UInt64(max(1, sysconf(Int32(_SC_CLK_TCK))))
        return (user + system) * 1_000_000_000 / hertz
        #endif
    }

    /// The process's current working directory, as the kernel reports it.
    package static func workingDirectory(pid: pid_t) -> String? {
        #if canImport(Darwin)
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
        #else
        return try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/cwd")
        #endif
    }

    /// The file a process has open as `descriptor`, or nil when it isn't a file.
    package static func openFilePath(pid: pid_t, descriptor: Int32) -> String? {
        #if canImport(Darwin)
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvip.vip_path) { raw in
            let bytes = raw.bindMemory(to: CChar.self)
            guard let base = bytes.baseAddress, base.pointee != 0 else { return nil }
            return String(cString: base)
        }
        #else
        guard let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/fd/\(descriptor)"),
              path.hasPrefix("/") else { return nil }
        return path
        #endif
    }

    /// The executable a process runs.
    package static func executablePath(pid: pid_t) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
        #else
        return try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
        #endif
    }

    /// A file's last modification time, in seconds since 1970.
    package static func modificationTime(_ info: stat) -> Double {
        #if canImport(Darwin)
        Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        #else
        Double(info.st_mtim.tv_sec) + Double(info.st_mtim.tv_nsec) / 1_000_000_000
        #endif
    }

    // MARK: Foundation differences

    /// Runs `body` in an autorelease pool where Foundation has them (Apple platforms).
    package static func withAutoreleasePool<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(Darwin)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }

    /// `path` with the home folder written as `~`.
    package static func abbreviatingHome(_ path: String) -> String {
        #if canImport(Darwin)
        (path as NSString).abbreviatingWithTildeInPath
        #else
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
        #endif
    }

    /// Whether a number from `JSONSerialization` or a property list is a Boolean.
    package static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        String(cString: number.objCType) == "c" && (number.int8Value == 0 || number.int8Value == 1)
            && type(of: number) == type(of: NSNumber(value: true))
        #endif
    }

    /// Whether a number holds a floating-point value rather than an integer.
    package static func isFloatingPoint(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        CFNumberIsFloatType(number)
        #else
        ["f", "d"].contains(String(cString: number.objCType))
        #endif
    }
}

/// Calls a handler once when a process exits.
package final class ProcessExitWatch: @unchecked Sendable {
    #if canImport(Darwin)
    private let source: DispatchSourceProcess
    #elseif os(Linux)
    private let source: DispatchSourceRead?
    #endif

    package init(pid: pid_t, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        #if canImport(Darwin)
        source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler(handler: handler)
        source.resume()
        #elseif os(Linux)
        typealias OpenPID = @convention(c) (pid_t, UInt32) -> Int32
        guard let symbol = dlsym(nil, "pidfd_open") else {
            source = nil
            return
        }
        let openPID = unsafeBitCast(symbol, to: OpenPID.self)
        let descriptor = openPID(pid, 0)
        guard descriptor >= 0 else {
            source = nil
            if errno == ESRCH { queue.async(execute: handler) }
            return
        }
        let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        reader.setEventHandler {
            reader.cancel()
            handler()
        }
        reader.setCancelHandler { POSIX.close(descriptor) }
        source = reader
        reader.resume()
        #endif
    }

    package func cancel() {
        #if canImport(Darwin)
        source.cancel()
        #elseif os(Linux)
        source?.cancel()
        #endif
    }

    deinit { cancel() }
}

#if os(Linux)
private struct InotifyEvent {
    let descriptor: Int32
    let mask: UInt32
    let name: String
}

private func readInotifyEvents(_ fd: Int32) -> [InotifyEvent] {
    var bytes = [UInt8](repeating: 0, count: 64 * 1024)
    let count = bytes.withUnsafeMutableBytes { POSIX.read(fd, $0.baseAddress, $0.count) }
    guard count > 0 else { return [] }
    return bytes.withUnsafeBytes { bytes in
        var events: [InotifyEvent] = []
        var offset = 0
        let headerSize = MemoryLayout<inotify_event>.size
        while offset + headerSize <= count {
            let event = bytes.loadUnaligned(fromByteOffset: offset, as: inotify_event.self)
            let start = offset + headerSize
            let end = start + Int(event.len)
            guard end <= count else { break }
            let name = String(decoding: bytes[start..<end].prefix { $0 != 0 }, as: UTF8.self)
            events.append(InotifyEvent(descriptor: event.wd, mask: event.mask, name: name))
            offset = end
        }
        return events
    }
}

/// Dispatch integration for Linux file notifications. Reading one buffer lets
/// Dispatch coalesce bursts while still reporting a refresh after a queue overflow.
package final class LinuxFileWatch: @unchecked Sendable {
    private let source: DispatchSourceRead

    package convenience init?(directory: URL, names: Set<String>, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        self.init(
            path: directory.path, mask: UInt32(IN_MODIFY | IN_MOVED_TO | IN_CREATE | IN_DELETE),
            names: names, queue: queue, handler: handler
        )
    }

    fileprivate convenience init?(fileDescriptor: Int32, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        self.init(path: "/proc/self/fd/\(fileDescriptor)", mask: UInt32(IN_MODIFY | IN_CLOSE_WRITE),
                  names: nil, queue: queue, handler: handler)
    }

    private init?(path: String, mask: UInt32, names: Set<String>?, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        let fd = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
        guard fd >= 0 else { return nil }
        guard inotify_add_watch(fd, path, mask) >= 0 else {
            POSIX.close(fd)
            return nil
        }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            if readInotifyEvents(fd).contains(where: { event in
                event.mask & UInt32(IN_Q_OVERFLOW) != 0 || (names?.contains(event.name) ?? true)
            }) { handler() }
        }
        source.setCancelHandler { POSIX.close(fd) }
        source.resume()
    }

    package func cancel() { source.cancel() }
    deinit { source.cancel() }
}

/// One inotify descriptor for a workspace. Directory registration and updates
/// stay on a utility queue so large repositories do not block the UI.
package final class LinuxWorkspaceFileWatch {
    private let source: DispatchSourceRead
    private let retry: DispatchSourceTimer

    package init?(paths: [String], handler: @escaping @Sendable () -> Void) {
        let fd = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
        guard fd >= 0 else { return nil }
        let queue = DispatchQueue(label: "playhouse.workspace-inotify", qos: .utility)
        let tree = WatchTree(
            fd: fd,
            roots: paths.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath() }
        )
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            let events = readInotifyEvents(fd)
            if tree.update(events) { DispatchQueue.main.async(execute: handler) }
        }
        source.setCancelHandler { POSIX.close(fd) }
        retry = DispatchSource.makeTimerSource(queue: queue)
        retry.schedule(deadline: .now() + .seconds(3), repeating: .seconds(3), leeway: .milliseconds(300))
        retry.setEventHandler {
            guard tree.coverageIncomplete else { return }
            let watched = tree.watchedPaths
            tree.rebuild()
            // A folder that came back (the watched set changed) may hold changes, and a folder
            // that exists but can't be watched (the inotify limit, no permission) is polled here.
            // A folder that is still missing changed nothing: reporting it would rescan every
            // 3 seconds for as long as it stays missing.
            guard tree.watchedPaths != watched || tree.hasUnwatchableFolder else { return }
            DispatchQueue.main.async(execute: handler)
        }
        queue.async {
            tree.rebuild()
            DispatchQueue.main.async(execute: handler)
        }
        source.resume()
        retry.resume()
    }

    package func cancel() {
        retry.cancel()
        source.cancel()
    }

    deinit { cancel() }

    // Only accessed by the watcher queue, including initial registration.
    private final class WatchTree: @unchecked Sendable {
        let fd: Int32
        let roots: [URL]
        private var paths: [Int32: URL] = [:]
        private(set) var coverageIncomplete = false
        /// A folder that exists could not be watched, so only polling sees its changes.
        private(set) var hasUnwatchableFolder = false
        var watchedPaths: Set<URL> { Set(paths.values) }

        init(fd: Int32, roots: [URL]) {
            self.fd = fd
            self.roots = roots
        }

        func rebuild() {
            for descriptor in paths.keys { inotify_rm_watch(fd, descriptor) }
            paths.removeAll()
            coverageIncomplete = false
            hasUnwatchableFolder = false
            for root in roots { addTree(root) }
        }

        func update(_ events: [InotifyEvent]) -> Bool {
            var changed = false
            var rescan = false
            for event in events {
                if event.mask & UInt32(IN_Q_OVERFLOW | IN_MOVE_SELF) != 0 { rescan = true }
                if event.mask & UInt32(IN_DELETE_SELF) != 0,
                   let path = paths[event.descriptor], roots.contains(path) {
                    rescan = true
                }
                if event.mask & UInt32(IN_IGNORED) != 0 {
                    paths.removeValue(forKey: event.descriptor)
                    continue
                }
                changed = true
                if event.mask & UInt32(IN_ISDIR) != 0,
                   event.mask & UInt32(IN_CREATE | IN_MOVED_TO) != 0,
                   let path = paths[event.descriptor] {
                    addTree(path.appendingPathComponent(event.name, isDirectory: true))
                }
            }
            if rescan { rebuild() }
            return changed || rescan
        }

        private func addTree(_ root: URL) {
            guard addDirectory(root) else { return }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            guard let listing = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return }
            for case let url as URL in listing {
                let info = try? url.resourceValues(forKeys: keys)
                if info?.isSymbolicLink == true { listing.skipDescendants() }
                if info?.isDirectory == true, info?.isSymbolicLink != true {
                    if url.lastPathComponent == "objects", url.deletingLastPathComponent().lastPathComponent == ".git" {
                        listing.skipDescendants()
                    } else {
                        _ = addDirectory(url)
                    }
                }
            }
        }

        private func addDirectory(_ path: URL) -> Bool {
            let flags = UInt32(IN_ONLYDIR | IN_DONT_FOLLOW | IN_MODIFY | IN_ATTRIB |
                               IN_CREATE | IN_DELETE | IN_MOVED_TO | IN_MOVED_FROM | IN_MOVE_SELF | IN_DELETE_SELF)
            let descriptor = inotify_add_watch(fd, path.path, flags)
            guard descriptor >= 0 else {
                coverageIncomplete = true
                if errno != ENOENT && errno != ENOTDIR { hasUnwatchableFolder = true }
                return false
            }
            paths[descriptor] = path
            return true
        }
    }
}
#endif

/// Calls a handler when a file open as `descriptor` grows or is written.
package final class FileWriteWatch: @unchecked Sendable {
    #if canImport(Darwin)
    private let source: DispatchSourceFileSystemObject
    #elseif os(Linux)
    private let source: LinuxFileWatch?
    #endif

    package init(descriptor: Int32, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        #if canImport(Darwin)
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.extend, .write], queue: queue)
        source.setEventHandler(handler: handler)
        source.resume()
        #elseif os(Linux)
        source = LinuxFileWatch(fileDescriptor: descriptor, queue: queue, handler: handler)
        #endif
    }

    package func cancel() {
        #if canImport(Darwin)
        source.cancel()
        #elseif os(Linux)
        source?.cancel()
        #endif
    }
}
