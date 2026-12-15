import Foundation
import Testing
@testable import MySticks

@Test func usbDiscoveryRejectsDuplicatesAndNetworkTargets() {
    let listing = """
    List of devices attached
    openstick-1917 device usb:1 model:Nexus_4
    0123456789 device usb:2 model:UFI
    duplicated device usb:3
    duplicated offline usb:4
    192.0.2.1:5555 device model:UFI
    emulator-5554 device
    -wrong device usb:5
    invalid unauthorized usb:6
    """
    #expect(DeviceRegistry.usbDevices(listing).map(\.serial) == ["openstick-1917", "0123456789"])
}

@Test func explicitPairingPinsBoardAndIsolatesPorts() throws {
    let suite = "mysticks.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var registry = DeviceRegistry(defaults: defaults)
    let serial = "0123456789"
    #expect(registry.id(for: serial) == nil)
    #expect(registry.verifiedID(serial: "openstick-1917", label: "1679", boardID: "0x1234", defaults: defaults) == nil)
    #expect(registry.verifiedID(serial: "openstick-1917", label: "1917", boardID: "0x1234", defaults: defaults) == "1917")
    #expect(throws: (any Error).self) { try registry.candidate(serial: serial, label: "1679", boardID: "0x0000") }
    let third = try registry.candidate(serial: serial, label: "1679", boardID: "0x12345678")
    try registry.save(third, defaults: defaults)
    registry = DeviceRegistry(defaults: defaults)
    #expect(registry.verifiedID(serial: serial, label: "1679", boardID: "0x12345678", defaults: defaults) == third.id)
    #expect(registry.verifiedID(serial: serial, label: "1679", boardID: "0x9999", defaults: defaults) == nil)
    #expect(registry.verifiedID(serial: serial, label: "1917", boardID: "0x12345678", defaults: defaults) == nil)
    #expect(throws: (any Error).self) { try registry.candidate(serial: "other", label: "new", boardID: "0x12345678") }
    let fourth = try registry.candidate(serial: "openstick-3012", label: "wifi-3012", boardID: "0xabcd")
    try registry.save(fourth, defaults: defaults)
    let ids = ["1917", "1679", third.id, fourth.id]
    #expect(Set(ids.compactMap { registry.slot(for: $0) }).count == 4)
    try registry.forget(third, defaults: defaults)
    #expect(DeviceRegistry(defaults: defaults).id(for: serial) == nil)
    #expect(registry.slot(for: fourth.id) == fourth.slot)
}

@Test func networkPlanEncoding() throws {
    let request = NetworkPlan(hotspot_gateway: "10.43.0.1/24")
    let json = try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(request))
    #expect(json["action"] == "start")
    #expect(json["hotspot_gateway"] == "10.43.0.1/24")
    #expect(json["edit_token"] == nil)
}
