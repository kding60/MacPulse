import Darwin
import Foundation

/// Raise when the app starts relying on new helper behaviour, together with BatteryService.requiredHelperVersion.
let helperVersion = 2

/// Outlives the app while charging is paused or the adapter is cut off, so neither can be left behind.
/// The app normally undoes both itself; this covers a crash, a force quit or a hang.
enum HoldWatcher {
    /// Blocks until nothing is held any more. Releases the hold when the owner exits, and for as long as the
    /// battery is at the safety floor.
    /// After the owner's exit `release` is retried until nothing reads as held, since a failure would leave the Mac
    /// draining on AC: a few times quickly, then at the poll interval for about two hours. It stops early once
    /// a new owner has taken over, whose hold is not ours to undo.
    static func run(
        owner: pid_t,
        pollSeconds: Int = 60,
        retrySeconds: UInt32 = 2,
        isHeld: () -> Bool,
        isAtSafetyFloor: () -> Bool,
        isReplaced: () -> Bool = { false },
        release: () -> Void
    ) {
        func releaseWithRetry() {
            for attempt in 0..<125 where !isReplaced() {
                release()
                if !isHeld() { return }
                sleep(attempt < 5 ? retrySeconds : UInt32(pollSeconds))
            }
        }

        let queue = kqueue()
        guard queue >= 0 else { return releaseWithRetry() }
        defer { close(queue) }
        var exitEvent = kevent(
            ident: UInt(owner), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
            fflags: NOTE_EXIT, data: 0, udata: nil
        )
        guard kevent(queue, &exitEvent, 1, nil, 0, nil) == 0 else { return releaseWithRetry() } // Already gone

        while isHeld() {
            if isAtSafetyFloor() {
                release()
                if !isHeld() { return }
            }
            var fired = kevent()
            var timeout = timespec(tv_sec: pollSeconds, tv_nsec: 0)
            if kevent(queue, nil, 0, &fired, 1, &timeout) > 0 {
                if isHeld() { releaseWithRetry() }
                return
            }
        }
    }

    /// Records whose hold is in force, so the watcher of an earlier owner leaves it alone.
    static func recordOwner(_ owner: pid_t, path: String) {
        let fd = open(path, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let text = "\(owner)"
        _ = text.withCString { write(fd, $0, strlen($0)) }
    }

    /// Whether another process that is still running now owns the hold.
    static func isReplaced(owner: pid_t, path: String) -> Bool {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let current = pid_t(text), current > 1, current != owner else { return false }
        return kill(current, 0) == 0 || errno == EPERM
    }

    /// Ensures one watcher per owner. Waits briefly in case a previous one is just finishing.
    static func acquireLock(path: String, attempts: Int = 10) -> Bool {
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return true } // Two watchers are harmless; none is not
        for attempt in 0..<attempts {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true } // Held until this process exits
            if attempt < attempts - 1 { usleep(500_000) }
        }
        close(fd)
        return false
    }

    /// Starts a process in its own session with no inherited files, so it survives sudo and the app.
    static func spawnDetached(path: String, arguments: [String]) -> Bool {
        var attributes: posix_spawnattr_t?
        var files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&files)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        for fd in 0...2 as ClosedRange<Int32> {
            posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0)
        }
        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        return posix_spawn(&pid, path, &files, &attributes, &argv, &environment) == 0
    }

    static func executablePath() -> String? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}
