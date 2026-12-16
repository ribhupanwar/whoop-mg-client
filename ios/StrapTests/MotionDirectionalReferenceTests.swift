import XCTest
@testable import Strap

final class MotionDirectionalReferenceTests: XCTestCase {
    func testConstantMagnitudeRotation() throws {
        for hz in [20,25,50,100] {
            let n = hz*10
            let zero = Array(repeating: 0.0, count: n)
            let x = (0..<n).map { cos(2*Double.pi*Double($0)/Double(hz)) }
            let y = (0..<n).map { sin(2*Double.pi*Double($0)/Double(hz)) }
            let still = try XCTUnwrap(MotionDirectionalReference.features([Array(repeating: 1,count:n),zero,zero,zero,zero,zero],hz:hz))
            let move = try XCTUnwrap(MotionDirectionalReference.features([x,y,zero,zero,zero,zero],hz:hz))
            XCTAssertEqual(still[0],move[0],accuracy:1e-12)
            XCTAssertEqual(Array(still[1..<8]),Array(repeating:0,count:7))
            XCTAssertEqual(move[1],log(2),accuracy:1e-12)
            XCTAssertEqual(move[3],1,accuracy:1e-12)
            XCTAssertEqual(move[6],0.9,accuracy:1e-12)
            XCTAssertEqual(move[7],0.8,accuracy:1e-12)
            XCTAssertEqual(Array(move[8...]),Array(repeating:0,count:8))
        }
    }

    func testInvalidInputAndRotationInvariance() throws {
        let x = (0..<500).map { cos(Double($0)/10) }
        let y = (0..<500).map { sin(Double($0)/8) }
        let z = Array(repeating: 0.3,count:500)
        let a = zip(x,y).map { cos(0.73)*$0-sin(0.73)*$1 }
        let b = zip(x,y).map { sin(0.73)*$0+cos(0.73)*$1 }
        let first = try XCTUnwrap(MotionDirectionalReference.features([x,y,z,x,y,z],hz:50))
        let second = try XCTUnwrap(MotionDirectionalReference.features([a,b,z,a,b,z],hz:50))
        for (p,q) in zip(first,second) { XCTAssertEqual(p,q,accuracy:1e-12) }
        XCTAssertNil(MotionDirectionalReference.features([x,y,z,x,y,z],hz:49))
        XCTAssertNil(MotionDirectionalReference.features([x,y,z,x,y],hz:50))
        XCTAssertNil(MotionDirectionalReference.features([x,y,z,x,y,Array(repeating:.nan,count:500)],hz:50))
    }

    private func block(_ i: UInt32) -> Gen5IMUBuffer {
        let zero = Array(repeating: 0.0,count:100)
        return Gen5IMUBuffer(version:21,recordIndex:i*3,unix:1000+i,rawSubsecond:0,
            accelerationG:[Array(repeating:1,count:100),zero,zero],angularVelocityDPS:[zero,zero,zero],
            rawMetadata:.init(accelPrefix:[4,100,0,100,0,3,0],gyroPrefix:[100,0,100,0,0,0,0,0,0,0,0,0]))
    }

    func testQualifiedR21Window() throws {
        let blocks = (0..<10).map { block(UInt32($0)) }
        let v = try XCTUnwrap(MotionDirectionalReference.qualifiedR21Features(blocks))
        XCTAssertEqual(v.count,16)
        XCTAssertEqual(v[0],log(2),accuracy:1e-12)
        XCTAssertEqual(Array(v.dropFirst()),Array(repeating:0,count:15))
        XCTAssertNil(MotionDirectionalReference.qualifiedR21Features(Array(blocks.dropLast())))
        XCTAssertNil(MotionDirectionalReference.qualifiedR21Features(Array(blocks.dropLast())+[block(11)]))
        XCTAssertNil(MotionDirectionalReference.qualifiedR21Features(Array(blocks.dropLast())+[block(8)]))
    }
}
