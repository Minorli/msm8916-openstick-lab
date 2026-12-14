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

    static func inspectStatus(boardID: String) -> ModemBackupStatus {
        guard !boardID.isEmpty else {
            return ModemBackupStatus(isBackedUp: false, partitionCount: 0, directoryURL: nil, updatedAt: nil)
        }
        let dir = backupDirectory(for: boardID)
        var count = 0
        var latestDate: Date?
        for part in criticalPartitions {
            let file = dir.appendingPathComponent("\(part).bin")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 0 {
                count += 1
                if let mdate = attrs[.modificationDate] as? Date {
                    if latestDate == nil || mdate > latestDate! { latestDate = mdate }
                }
            }
        }
        return ModemBackupStatus(
            isBackedUp: count == criticalPartitions.count,
            partitionCount: count,
            directoryURL: count > 0 ? dir : nil,
            updatedAt: latestDate
        )
    }

    static func performColdBackup(adbPath: String, serial: String, boardID: String) throws -> ModemBackupStatus {
        let dir = backupDirectory(for: boardID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Legacy OpenStick adbd does not support `adb exec-out`; stage to /tmp then `adb pull` and clean up.
        _ = try runADB(adbPath: adbPath, args: ["-s", serial, "shell", "rm -rf /tmp/mysticks-bkp && mkdir -p /tmp/mysticks-bkp"])
        defer {
            _ = try? runADB(adbPath: adbPath, args: ["-s", serial, "shell", "rm -rf /tmp/mysticks-bkp"])
        }

        var shaLines: [String] = []
        for part in criticalPartitions {
            let remotePath = "/tmp/mysticks-bkp/\(part).bin"
            let outURL = dir.appendingPathComponent("\(part).bin")
            _ = try runADB(
                adbPath: adbPath,
                args: ["-s", serial, "shell", "dd if=/dev/disk/by-partlabel/\(part) of=\(remotePath) bs=65536 2>/dev/null && sync"]
            )
            _ = try runADB(adbPath: adbPath, args: ["-s", serial, "pull", remotePath, outURL.path])
            let data = try Data(contentsOf: outURL)
            guard !data.isEmpty else {
                throw ADBError.commandFailed("读取分区 \(part) 返回空数据")
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            shaLines.append("\(digest)  \(part).bin")
        }

        let manifestText = shaLines.joined(separator: "\n") + "\n"
        try manifestText.write(to: dir.appendingPathComponent("SHA256SUMS.txt"), atomically: true, encoding: .utf8)
        return inspectStatus(boardID: boardID)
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
