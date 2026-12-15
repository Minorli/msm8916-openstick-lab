import Foundation

struct ProcessResult: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data
}

enum ProcessRunnerError: Error {
    case timedOut
}

/// Runs a short-lived tool. Both pipes are drained while the child runs, so a
/// large output cannot fill a pipe buffer and stall the child until the timeout.
enum ProcessRunner {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()
        for (handle, box) in [(out.fileHandleForReading, outBox), (err.fileHandleForReading, errBox)] {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                box.data = handle.readDataToEndOfFile()
                group.leave()
            }
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 2)
            throw ProcessRunnerError.timedOut
        }
        // A daemon started by the tool may inherit the pipes. Do not wait on it forever.
        _ = group.wait(timeout: .now() + 5)
        return ProcessResult(status: process.terminationStatus, stdout: outBox.data, stderr: errBox.data)
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()
    var data: Data {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
