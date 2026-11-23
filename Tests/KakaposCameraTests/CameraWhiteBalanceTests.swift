//
//  CameraWhiteBalanceTests.swift
//  KakaposCameraTests
//
//  Created by Condy on 2026/11/23.
//

import XCTest
import KakaposMediaCore
@testable import KakaposCamera

final class CameraWhiteBalanceTests: XCTestCase {
    func testInvalidMeasurementsNeverReachAVFoundationConversion() {
        let invalid: [(SIMD3<Float>, Float)] = [
            ([0.99, 2, 2], 4),
            ([2, 4.01, 2], 4),
            ([2, 2, .nan], 4),
            ([2, -.infinity, 2], 4),
            ([.infinity, 2, 2], 4),
            ([1, 1, 1], .nan),
            ([1, 1, 1], .infinity),
            ([1, 1, 1], 0)
        ]
        for (gains, maximum) in invalid {
            let value = CameraWhiteBalanceReading.read(gains: gains, maximumGain: maximum) {
                XCTFail("无效增益不应调用系统转换")
                return 0
            }
            XCTAssertNil(value)
        }
    }

    func testValidEndpointGainsUseSystemConversion() {
        let value = CameraWhiteBalanceReading.read(gains: [1, 2, 4], maximumGain: 4) { 5_500 }
        XCTAssertEqual(value, 5_500)
    }

    func testMissingWhiteBalanceKeepsOtherFactsAndCodableShape() throws {
        let observation = CameraHardwareObservation(
            point: .photoRequest,
            hostTimeSeconds: 1,
            iso: 80,
            minimumISO: 40,
            exposureSeconds: 0.01,
            exposureBiasEV: 0,
            fNumber: 1.8,
            temperatureKelvin: 0,
            tint: 0,
            whiteBalanceGains: [],
            whiteBalanceIsManual: false,
            torchActive: false,
            cameraIdentifier: "wide",
            zoomFactor: 2
        )
        let data = try JSONEncoder().encode(observation)
        let decoded = try JSONDecoder().decode(CameraHardwareObservation.self, from: data)
        XCTAssertEqual(decoded, observation)
        XCTAssertNil(decoded.whiteBalanceTemperatureAndTint)
        XCTAssertEqual(decoded.iso, 80)
        XCTAssertEqual(decoded.zoomFactor, 2)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["temperatureKelvin"] as? Double, 0)
        XCTAssertEqual(payload["tint"] as? Double, 0)
    }
}
