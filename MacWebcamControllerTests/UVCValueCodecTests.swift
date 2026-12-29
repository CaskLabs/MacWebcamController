import XCTest
@testable import MacWebcamController

final class UVCValueCodecTests: XCTestCase {
    func testDecodesUnsignedLittleEndianValues() {
        XCTAssertEqual(UVCValueCodec.decode(Data([0xFE]), signed: false), 254)
        XCTAssertEqual(UVCValueCodec.decode(Data([0x34, 0x12]), signed: false), 0x1234)
        XCTAssertEqual(UVCValueCodec.decode(Data([0x78, 0x56, 0x34, 0x12]), signed: false), 0x12345678)
    }

    func testDecodesSignedValues() {
        XCTAssertEqual(UVCValueCodec.decode(Data([0xFE]), signed: true), -2)
        XCTAssertEqual(UVCValueCodec.decode(Data([0x00, 0x80]), signed: true), -32768)
        XCTAssertEqual(UVCValueCodec.decode(Data([0xFE, 0xFF, 0xFF, 0xFF]), signed: true), -2)
    }

    func testEncodesLittleEndianAndNegativeValues() {
        XCTAssertEqual(UVCValueCodec.encode(0x1234, length: 2), Data([0x34, 0x12]))
        XCTAssertEqual(UVCValueCodec.encode(0x12345678, length: 4), Data([0x78, 0x56, 0x34, 0x12]))
        XCTAssertEqual(UVCValueCodec.encode(-2, length: 2), Data([0xFE, 0xFF]))
    }

    func testPanTiltPayloadKeepsOtherAxisAndRejectsShortTransfers() throws {
        let packet = NSMutableData(data: Data([0, 0, 0, 0, 0xFE, 0xFF, 0xFF, 0xFF]))
        XCTAssertEqual(try UVCValueCodec.value(for: .tiltAbsolute, in: packet), -2)
        try UVCValueCodec.set(-65536, for: .panAbsolute, in: packet)
        XCTAssertEqual(packet as Data, Data([0, 0, 0xFF, 0xFF, 0xFE, 0xFF, 0xFF, 0xFF]))
        try UVCValueCodec.set(7200, for: .tiltAbsolute, in: packet)
        XCTAssertEqual(try UVCValueCodec.value(for: .panAbsolute, in: packet), -65536)
        XCTAssertEqual(try UVCValueCodec.value(for: .tiltAbsolute, in: packet), 7200)
        packet.length = 4
        XCTAssertThrowsError(try UVCValueCodec.value(for: .panAbsolute, in: packet))
        XCTAssertThrowsError(try UVCValueCodec.set(0, for: .tiltAbsolute, in: packet))
    }

    func testFramingControlMetadataAndCLI() throws {
        let zoom = NSMutableData(data: Data([0x00, 0x80]))
        XCTAssertEqual(try UVCValueCodec.value(for: .zoomAbsolute, in: zoom), 32768)
        XCTAssertEqual(UVCControl.zoomAbsolute.selector, 0x0B)
        XCTAssertEqual(UVCControl.zoomAbsolute.descriptorBitPosition, 9)
        for axis in [UVCControl.panAbsolute, .tiltAbsolute] {
            XCTAssertEqual(axis.selector, 0x0D)
            XCTAssertEqual(axis.descriptorBitPosition, 11)
            XCTAssertEqual(axis.dataLength, 8)
        }
        for control in [UVCControl.zoomAbsolute, .panAbsolute, .tiltAbsolute] {
            XCTAssertEqual(control.unitType, .cameraTerminal)
            XCTAssertEqual(UVCControl.resolve(control.cliName), control)
            XCTAssertThrowsError(try UVCControlRange.read(for: control, currentValue: 20) {
                $0 == .getMinimum ? 0 : 10
            })
        }
    }

    func testUnsupportedLengthsAreSafe() {
        XCTAssertEqual(UVCValueCodec.decode(Data([1, 2, 3]), signed: false), 0)
        XCTAssertEqual(UVCValueCodec.encode(42, length: 3), Data(repeating: 0, count: 3))
    }
}
