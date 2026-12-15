import Foundation

struct PairedStick: Codable, Equatable, Sendable, Identifiable {
    let serial: String
    let boardDigest: String
    let remoteLabel: String
    let slot: Int

    // Independent of hostname, including the shared factory hostname 4G-wifi.
    var id: String { "usb-" + boardDigest.prefix(10) }
}

struct DeviceRegistry {
    private static let key = "mysticks.paired.v1"
    private static let builtins = ["openstick-1917": "1917", "openstick-1679": "1679"]
    private(set) var records: [PairedStick]

    init(defaults: UserDefaults = .standard) {
        records = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode([PairedStick].self, from: $0)
        } ?? []
    }

    static func usbDevices(_ listing: String) -> [ADBDeviceSummary] {
        let rows = listing.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace) }
        return rows.compactMap { parts in
            guard parts.count >= 2, parts[1] == "device",
                  parts.contains(where: { $0.hasPrefix("usb:") }),
                  rows.filter({ $0.first == parts.first }).count == 1 else { return nil }
            let serial = String(parts[0])
            guard serial.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$"#, options: .regularExpression) != nil else { return nil }
            let model = parts.first(where: { $0.hasPrefix("model:") }).map { String($0.dropFirst(6)) }
            return ADBDeviceSummary(serial: serial, state: "device", model: model ?? "USB")
        }
    }

    func id(for serial: String) -> String? {
        Self.builtins[serial] ?? records.first(where: { $0.serial == serial })?.id
    }

    func verifiedID(serial: String, label: String, boardID: String, defaults: UserDefaults = .standard) -> String? {
        guard Self.validBoard(boardID) else { return nil }
        let digest = DeviceIdentity.board(boardID)
        if let id = Self.builtins[serial] {
            let saved = defaults.string(forKey: "mysticks.board.\(id)")
            return id == label && (saved == nil || saved == digest) ? id : nil
        }
        return records.first { $0.serial == serial && $0.remoteLabel == label && $0.boardDigest == digest }?.id
    }

    static func validBoard(_ value: String) -> Bool {
        value.range(of: #"^0x[0-9A-Fa-f]{4,16}$"#, options: .regularExpression) != nil &&
            value.dropFirst(2).contains(where: { $0 != "0" })
    }

    func candidate(serial: String, label: String, boardID: String) throws -> PairedStick {
        let digest = DeviceIdentity.board(boardID)
        guard Self.validBoard(boardID), !label.isEmpty, id(for: serial) == nil,
              !records.contains(where: { $0.boardDigest.prefix(10) == digest.prefix(10) }),
              let slot = (2...81).first(where: { n in !records.contains(where: { $0.slot == n }) }) else {
            throw ADBError.commandFailed("板号无效、设备已配对或没有可用端口")
        }
        return PairedStick(serial: serial, boardDigest: digest, remoteLabel: label, slot: slot)
    }

    mutating func save(_ item: PairedStick, defaults: UserDefaults = .standard) throws {
        guard id(for: item.serial) == nil, !records.contains(where: { $0.id == item.id || $0.slot == item.slot }) else {
            throw ADBError.commandFailed("配对记录已变更，请重新核验")
        }
        let next = records + [item]
        defaults.set(try JSONEncoder().encode(next), forKey: Self.key)
        records = next
    }

    mutating func forget(_ item: PairedStick, defaults: UserDefaults = .standard) throws {
        let next = records.filter { $0 != item }
        defaults.set(try JSONEncoder().encode(next), forKey: Self.key)
        defaults.removeObject(forKey: "mysticks.board.\(item.id)")
        records = next
    }

    func slot(for id: String) -> Int? {
        switch id {
        case "1917": return 0
        case "1679": return 1
        default: return records.first { $0.id == id }?.slot
        }
    }
}
