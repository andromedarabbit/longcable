import Foundation
import XCTest
@testable import LongcableCore

final class PartialConfigurationTests: XCTestCase {
  // Two independent functions: a vendor HID and a bulk-only disk.
  static let composite = Data([
    9, 2, 64, 0, 2, 1, 0, 0x80, 50,
    9, 4, 0, 0, 2, 3, 0, 0, 0,
    9, 0x21, 0x11, 1, 0, 1, 0x22, 27, 0,
    7, 5, 0x81, 3, 64, 0, 1, 7, 5, 2, 3, 64, 0, 1,
    9, 4, 1, 0, 2, 8, 6, 0x50, 0,
    7, 5, 0x83, 2, 64, 0, 0, 7, 5, 4, 2, 64, 0, 0
  ])

  func testOnlyFailedFunctionIsOmittedAndOriginalIdentitySurvives() throws {
    var record = Data(count: 312)
    record[310] = 1; record[311] = 2
    let original = Identity(record: record, classes: Data([3,0,0,0,8,6,0x50,0]),
      configuration: 1, overlaySerial: false, name: "test", serial: "")
    for number: UInt8 in [0, 1] {
      let partial = try XCTUnwrap(PartialConfiguration(Self.composite, opened: [number], failed: [UInt32(1 - number)]))
      let view = partial.export(original)
      XCTAssertEqual(view.record[311], 1)
      XCTAssertEqual(view.classes, number == 0 ? Data([3,0,0,0]) : Data([8,6,0x50,0]))
      XCTAssertEqual(partial.physicalNumbers, [number])
      XCTAssertEqual(partial.descriptor[4], 1)
      XCTAssertEqual(partial.descriptor[11], 0)
      XCTAssertEqual(Int(partial.descriptor.u16LE(2)), partial.descriptor.count)
      XCTAssertEqual(partial.descriptor.count, number == 0 ? 41 : 32)
      let eps = try XCTUnwrap(interfaceEndpoints(partial.descriptor, number: 0, alternate: 0, highSpeed: false))
      XCTAssertEqual(eps.map(\.address), number == 0 ? [0x81, 2] : [0x83, 4])
    }
    XCTAssertEqual(original.record[311], 2)
    XCTAssertEqual(original.classes.count, 8)
  }

  func testNeverSplitsUncertainOrDependentFunctions() {
    for failed: Set<UInt32> in [[], [0], [2], [.max], [0,1]] {
      XCTAssertNil(PartialConfiguration(Self.composite, opened: [0], failed: failed))
    }
    for opened: Set<UInt8> in [[], [0,1], [2]] {
      XCTAssertNil(PartialConfiguration(Self.composite, opened: opened, failed: [1]))
    }
    for (offset, value) in [(2, 60), (9, 0), (10, 11), (14, 2), (43, 0), (44, 1), (45, 3), (52, 0x81)] {
      var invalid = Self.composite
      invalid[offset] = UInt8(value)
      XCTAssertNil(PartialConfiguration(invalid, opened: [0], failed: [1]), "offset \(offset)")
    }
    for length in 0..<Self.composite.count {
      XCTAssertNil(PartialConfiguration(Data(Self.composite.prefix(length)), opened: [0], failed: [1]))
    }
  }

  func testImportRetriesAllInterfacesAfterPartialSessionEnds() throws {
    let target = StubSessionTarget()
    var record = Data(count: 312)
    record[310] = 1; record[311] = 2
    target.identity = Identity(record: record, classes: Data([3,0,0,0,8,6,0x50,0]),
      configuration: 1, overlaySerial: false, name: "test", serial: "")
    for count: UInt8 in [1, 2] {
      let device = FakeUSBTransport()
      if count == 1 {
        device.partialConfiguration = try XCTUnwrap(PartialConfiguration(Self.composite, opened: [0], failed: [1]))
      }
      target.device = device
      var pair: [Int32] = [0, 0]
      guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return XCTFail("socketpair") }
      let server = Connection(pair[0]), peer = Connection(pair[1])
      defer { server.closeSocket(); peer.closeSocket() }
      XCTAssertEqual(shutdown(peer.fd, SHUT_WR), 0)
      Session(target, server).run()
      XCTAssertEqual(try XCTUnwrap(peer.read(8)).u32(4), 0)
      XCTAssertEqual(try XCTUnwrap(peer.read(312))[311], count)
      XCTAssertEqual(target.identity?.record[311], 2)
      XCTAssertTrue(device.released)
    }
  }

  func testUnavailableDeviceDoesNotBlockOtherSlotOrDisconnectActiveSession() throws {
    let config = TargetConfig(vendor: 1, product: 2, location: 1, label: "FIRST")
    let other = TargetConfig(vendor: 3, product: 4, location: 2, label: "SECOND")
    let context = { ([config, other], [LocalUSBDevice]()) }
    let broken = Target(config, slot: 0, context: context, registryIdentity: { _ in 1 },
      identityLoader: { _,_,_ in throw USBError.message("test: interface unavailable") })
    let healthy = Target(other, slot: 1, context: context, registryIdentity: { _ in 2 },
      identityLoader: { _,bus,_ in Identity(record: Data(count: 312), classes: Data(), configuration: 1,
        overlaySerial: false, name: bus, serial: "") })
    let list = { [broken, healthy].compactMap { $0.listedIdentity()?.name } }
    XCTAssertEqual(list(), ["1-2"])
    XCTAssertEqual(healthy.wireID, 0x10002)
    var pair: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return XCTFail("socketpair") }
    let connection = Connection(pair[0]), peer = Connection(pair[1])
    defer { connection.closeSocket(); peer.closeSocket() }
    healthy.captureLock.lock()
    defer { healthy.ended(); healthy.captureLock.unlock() }
    XCTAssertTrue(healthy.begin(connection))
    healthy.attached(2)
    XCTAssertEqual(list(), ["1-2"])
    XCTAssertEqual(healthy.snapshot().state, "Connected to Windows")
    XCTAssertTrue(connection.write(Data([42])))
    XCTAssertEqual(peer.read(1), Data([42]))
  }
}
