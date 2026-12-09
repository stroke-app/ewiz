import Foundation

/// Minimal synchronous command runner used by the daemon's root actions.
enum Shell {
    /// Kills the command after `timeout` seconds and returns nil. Without it, one stuck
    /// child (a `pkill` on a Mac under heavy load sat for minutes) blocked the daemon
    /// before it opened its socket, and the app showed "Starting helper..." forever.
    @discardableResult
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 10) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
            let box = DataBox()
            let done = DispatchSemaphore(value: 0)
            let reader = out.fileHandleForReading
            DispatchQueue.global().async {
                box.data = reader.readDataToEndOfFile()
                done.signal()
            }
            if done.wait(timeout: .now() + timeout) == .timedOut {
                proc.terminate()
                kill(proc.processIdentifier, SIGKILL)
                return nil
            }
            proc.waitUntilExit()
            return proc.terminationStatus == 0 ? String(decoding: box.data, as: UTF8.self) : nil
        } catch {
            return nil
        }
    }
}

/// Carries the reader's output back across the semaphore, which orders the write before
/// the read.
private final class DataBox: @unchecked Sendable {
    var data = Data()
}
