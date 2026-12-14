// Copyright 2026 Denis Arnst (Sapd) — https://github.com/Sapd
// Licensed under GPL-3.0-or-later; see LICENSE.
import Foundation

// A session-local view. Only split independent HID and bulk-only storage functions;
// IADs, alternate settings and other class descriptors can refer to other interfaces.
struct PartialConfiguration {
  let descriptor: Data
  let physicalNumbers: [UInt8]
  let endpoints: Set<UInt8>
  private let classes: Data

  init?(_ bytes: Data, opened: Set<UInt8>, failed: Set<UInt32>) {
    guard bytes.startIndex == 0, bytes.count >= 9, bytes[0] == 9, bytes[1] == 2,
      bytes.u16LE(2) == bytes.count, !opened.isEmpty, !failed.isEmpty,
      opened.count + failed.count == Int(bytes[4]),
      failed == Set(0..<UInt32(bytes[4])).subtracting(opened.map(UInt32.init)) else { return nil }
    var result = Data(bytes.prefix(9)), classes = Data()
    var numbers = [UInt8](), allEndpoints = Set<UInt8>(), visible = Set<UInt8>()
    var offset = 9
    for number in 0..<bytes[4] {
      let start = offset
      guard offset + 9 <= bytes.count, bytes[offset] == 9, bytes[offset + 1] == 4,
        bytes[offset + 2] == number, bytes[offset + 3] == 0 else { return nil }
      let count = Int(bytes[offset + 4]), kind = bytes[offset + 5]
      offset += 9
      switch kind {
      case 3:
        guard offset + 9 <= bytes.count, bytes[offset + 1] == 0x21,
          bytes[offset + 5] > 0, Int(bytes[offset]) == 6 + 3 * Int(bytes[offset + 5]),
          offset + Int(bytes[offset]) <= bytes.count, bytes[offset + 6] == 0x22 else { return nil }
        offset += Int(bytes[offset])
      case 8:
        guard bytes[start + 7] == 0x50, count == 2 else { return nil }
      default: return nil
      }
      var directions = Set<UInt8>()
      for _ in 0..<count {
        guard offset + 7 <= bytes.count, bytes[offset] == 7, bytes[offset + 1] == 5,
          bytes[offset + 3] == (kind == 3 ? 3 : 2), bytes.u16LE(offset + 4) & 0x7ff != 0
        else { return nil }
        let address = bytes[offset + 2]
        guard address & 0x0f != 0, address & 0x70 == 0,
          allEndpoints.insert(address).inserted else { return nil }
        directions.insert(address & 0x80)
        if opened.contains(number) { visible.insert(address) }
        offset += 7
      }
      guard directions.contains(0x80), kind != 8 || directions.contains(0) else { return nil }
      guard opened.contains(number) else { continue }
      let index = result.count
      result.append(bytes[start..<offset])
      result[index + 2] = UInt8(numbers.count)
      numbers.append(number)
      classes.append(bytes[(start + 5)..<(start + 8)])
      classes.append(0)
    }
    guard offset == bytes.count, numbers.count == opened.count else { return nil }
    result[2] = UInt8(truncatingIfNeeded: result.count)
    result[3] = UInt8(result.count >> 8)
    result[4] = UInt8(numbers.count)
    descriptor = result
    physicalNumbers = numbers
    endpoints = visible
    self.classes = classes
  }

  func export(_ identity: Identity) -> Identity {
    var view = identity
    view.record[311] = descriptor[4]
    view.classes = classes
    return view
  }
}
