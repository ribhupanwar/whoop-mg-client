import XCTest
@testable import Strap

final class HRSelectorFlagDiagnosticsTests: XCTestCase {
    func testDecoderParityAndBounds() {
        XCTAssertNil(HRSelectorFlagDiagnostics.decode(byte24Raw: nil))
        XCTAssertNil(HRSelectorFlagDiagnostics.decode(auxiliary12: nil))
        XCTAssertNil(HRSelectorFlagDiagnostics.decode(auxiliary12: Data(repeating: 0x80, count: 11)))

        let clear = HRSelectorFlagDiagnostics.decode(byte24Raw: 0x00)
        XCTAssertEqual(clear?.directSeedHRFallback, false)
        XCTAssertEqual(clear?.referenceCardiacBit6, false)

        let aux = Data([0x80] + Array(repeating: UInt8(0), count: 11))
        let bit7 = HRSelectorFlagDiagnostics.decode(auxiliary12: aux)
        XCTAssertEqual(bit7?.byte24Raw, 0x80)
        XCTAssertEqual(bit7?.directSeedHRFallback, true)
        XCTAssertEqual(bit7?.referenceCardiacBit6, false)

        let both = HRSelectorFlagDiagnostics.decode(byte24Raw: 0xC0)
        XCTAssertEqual(both?.directSeedHRFallback, true)
        XCTAssertEqual(both?.referenceCardiacBit6, true)
    }
}
