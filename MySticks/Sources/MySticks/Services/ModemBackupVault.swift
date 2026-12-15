import CryptoKit
import Foundation

struct ModemBackupStatus: Hashable, Sendable {
    let isBackedUp: Bool
    let partitionCount: Int
    let directoryURL: URL?
    let updatedAt: Date?
}

/// Safely backs up hardware-paired Qualcomm modem calibration partitions (fsg, fsc, modemst1, modemst2)
/// into ~/Library/Application Support/MySticks/Backups/<boardID>/ — strictly outside the git repository.
enum ModemBackupVault {
    static let criticalPartitions = ["fsg", "fsc", "modemst1", "modemst2"]

    static func backupDirectory(for boardID: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let safeID = boardID.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let folder = safeID.isEmpty ? "unknown" : safeID
        return base
            .appendingPathComponent("MySticks", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
    }

    struct Manifest: Codable {
        struct Entry: Codable {
            let bytes: Int
            let sha256: String
        }
        let board: String
        let created: Date
        let entries: [String: Entry]
    }

    static func inspectStatus(boardID: String) -> ModemBackupStatus {
        let root = backupDirectory(for: boardID)
        let empty = ModemBackupStatus(isBackedUp: false, partitionCount: 0, directoryURL: nil, updatedAt: nil)
        guard !boardID.isEmpty, let name = try? String(contentsOf: root.appendingPathComponent("current"), encoding: .utf8),
              UUID(uuidString: name) != nil else { return empty }
        return verify(root.appendingPathComponent(name), boardID: boardID) ?? empty
    }

    static func verify(_ dir: URL, boardID: String) -> ModemBackupStatus? {
        guard let raw = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: raw), manifest.board == boardID else { return nil }
        for part in criticalPartitions {
            guard let entry = manifest.entries[part], entry.bytes >= 512, entry.bytes % 512 == 0,
                  let data = try? Data(contentsOf: dir.appendingPathComponent(part + ".bin")),
                  data.count == entry.bytes, digest(data) == entry.sha256 else { return nil }
        }
        return .init(isBackedUp: true, partitionCount: criticalPartitions.count, directoryURL: dir, updatedAt: manifest.created)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func performOnlineBackup(adbPath: String, serial: String, boardID: String) throws -> ModemBackupStatus {
        guard !boardID.isEmpty else { throw ADBError.commandFailed("无法确认板号") }
        let name = UUID().uuidString
        let root = backupDirectory(for: boardID)
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let remote = "/tmp/mysticks-" + name
        func shell(_ cmd: String) throws -> String {
            try runADB(adbPath: adbPath, args: ["-s", serial, "shell", cmd]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard try shell("cat /sys/block/mmcblk0/device/serial") == boardID,
              try shell("umask 077 && mkdir \(remote) && echo ok") == "ok" else { throw ADBError.commandFailed("设备身份或临时目录异常") }
        defer { _ = try? shell("rm -f \(remote)/*.bin && rmdir \(remote)") }
        var entries: [String: Manifest.Entry] = [:]
        for part in criticalPartitions {
            let device = "/dev/disk/by-partlabel/" + part
            let tmp = remote + "/" + part + ".bin"
            let file = dir.appendingPathComponent(part + ".bin")
            let result = try shell("umask 077 && blockdev --getsize64 \(device) && dd if=\(device) of=\(tmp) bs=65536 2>/dev/null && sha256sum \(tmp)")
            let fields = result.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, let size = Int(fields[0]), size >= 512, fields[1].count == 64 else {
                throw ADBError.commandFailed("棒端读取 \(part) 失败")
            }
            _ = try runADB(adbPath: adbPath, args: ["-s", serial, "pull", tmp, file.path])
            let data = try Data(contentsOf: file)
            guard data.count == size, digest(data) == fields[1] else { throw ADBError.commandFailed("\(part) 长度或校验值不符") }
            entries[part] = .init(bytes: size, sha256: String(fields[1]))
        }
        let manifest = Manifest(board: boardID, created: Date(), entries: entries)
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
        guard let status = verify(dir, boardID: boardID), try shell("cat /sys/block/mmcblk0/device/serial") == boardID else {
            throw ADBError.commandFailed("设备或文件校验失败，仍使用上次备份")
        }
        try name.write(to: root.appendingPathComponent("current"), atomically: true, encoding: .utf8)
        return status
    }

    private static func runADB(adbPath: String, args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: adbPath)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if proc.terminationStatus != 0 {
            throw ADBError.commandFailed(stderr.isEmpty ? stdout : stderr)
        }
        return stdout
    }
}
