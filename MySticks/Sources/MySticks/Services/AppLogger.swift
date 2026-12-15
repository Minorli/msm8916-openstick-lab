import AppKit
import Foundation
import OSLog

/// Lightweight persistent file + Console.app logger stored at ~/Library/Logs/MySticks/mysticks.log.
/// Never records private keys, passwords, or SMS bodies.
final class AppLogger: @unchecked Sendable {
    static let shared = AppLogger()

    private let osLog = Logger(subsystem: "com.minorli.mysticks", category: "app")
    private let queue = DispatchQueue(label: "com.minorli.mysticks.logger", qos: .utility)
    private let maxFileBytes: UInt64 = 2 * 1024 * 1024 // 2 MB auto-rotate

    let logDirectoryURL: URL
    let logFileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        self.logDirectoryURL = base.appendingPathComponent("Logs/MySticks", isDirectory: true)
        self.logFileURL = logDirectoryURL.appendingPathComponent("mysticks.log")
        try? FileManager.default.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
    }

    func log(stickID: String, level: String, message: String) {
        let line = "\(Self.timestamp()) [\(level)] [\(stickID)] \(message)\n"
        switch level {
        case "WARN":
            osLog.warning("[\(stickID, privacy: .public)] \(message, privacy: .private)")
        default:
            osLog.info("[\(stickID, privacy: .public)] \(message, privacy: .private)")
        }

        queue.async { [logDirectoryURL, logFileURL, maxFileBytes] in
            try? FileManager.default.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: logFileURL.path),
               let size = attrs[.size] as? UInt64,
               size >= maxFileBytes {
                let backup = logDirectoryURL.appendingPathComponent("mysticks.prev.log")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.moveItem(at: logFileURL, to: backup)
            }
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: logFileURL.path),
               let handle = try? FileHandle(forWritingTo: logFileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: logFileURL, options: .atomic)
            }
        }
    }

    @MainActor
    func revealLogDirectory() {
        try? FileManager.default.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(logDirectoryURL)
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f.string(from: Date())
    }
}
