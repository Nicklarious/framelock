import Darwin
import Foundation

private let framelock_resume_pids: @convention(c) (Int32) -> Void = { _ in
    Emergency.resumePidFile()
}

private let framelock_atexit: @convention(c) () -> Void = {
    Emergency.resumePidFile()
}

/// If FrameLock dies while apps are SIGSTOP'd, this out-of-process helper
/// continues every recorded PID. Heartbeat is a unix-timestamp file the
/// pacer touches every loop; parent-death is the real safety net.
enum Emergency {
    static var pidFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("framelock-\(getuid())-pids.txt").path
    static var beatFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("framelock-\(getuid())-beat.txt").path

    static func resumePidFile() {
        guard let body = try? String(contentsOfFile: pidFile, encoding: .utf8) else { return }
        for line in body.split(whereSeparator: \.isNewline) {
            if let pid = Int32(line), pid > 1 {
                kill(pid, SIGCONT)
            }
        }
    }

    static func writePids(_ pids: [pid_t]) {
        let body = pids.map { String($0) }.joined(separator: "\n")
        try? body.write(toFile: pidFile, atomically: true, encoding: .utf8)
    }

    static func touchBeat() {
        let now = "\(Int(Date().timeIntervalSince1970 * 1000))\n"
        try? now.write(toFile: beatFile, atomically: true, encoding: .utf8)
    }

    static func clear() {
        resumePidFile()
        try? FileManager.default.removeItem(atPath: pidFile)
        try? FileManager.default.removeItem(atPath: beatFile)
    }
}

enum Watchdog {
    private static var process: Process?

    static func installSignalTraps() {
        signal(SIGTERM, framelock_resume_pids)
        signal(SIGINT, framelock_resume_pids)
        signal(SIGHUP, framelock_resume_pids)
        atexit(framelock_atexit)
    }

    static func start(parentPid: pid_t) {
        stop()
        let script = """
        PARENT="$1"
        FILE="$2"
        while /bin/kill -0 "$PARENT" 2>/dev/null; do
          /bin/sleep 0.12
        done
        if [[ -f "$FILE" ]]; then
          while IFS= read -r pid; do
            [[ -n "$pid" ]] && /bin/kill -CONT "$pid" 2>/dev/null
          done < "$FILE"
          /bin/rm -f "$FILE" "$3"
        fi
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", script, "--", "\(parentPid)", Emergency.pidFile, Emergency.beatFile]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            process = proc
        } catch {
            process = nil
        }
    }

    static func stop() {
        if let process, process.isRunning {
            process.terminate()
        }
        process = nil
    }
}
