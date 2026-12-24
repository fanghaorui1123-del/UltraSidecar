import Foundation

#if canImport(XCTest)
import XCTest
@testable import UltraSidecarCompanion
#endif

// MARK: - Shared Test Logic

private struct AssertionFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String = "assertion failed", line: Int = #line) throws {
    if !condition() {
        throw AssertionFailure(description: "Line \(line): \(message)")
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", line: Int = #line) throws {
    if actual != expected {
        let suffix = message.isEmpty ? "" : " (\(message))"
        throw AssertionFailure(description: "Line \(line): expected \(expected), got \(actual)\(suffix)")
    }
}

private func expectApprox(_ actual: Double, _ expected: Double, tolerance: Double = 1e-4, _ message: String = "", line: Int = #line) throws {
    if abs(actual - expected) > tolerance {
        let suffix = message.isEmpty ? "" : " (\(message))"
        throw AssertionFailure(description: "Line \(line): expected \(expected) ± \(tolerance), got \(actual)\(suffix)")
    }
}

private enum SharedTests {
    static func testShortMotionSpikeIgnored() throws {
        var sm = MotionStateMachine()
        // Baseline stationary sample.
        let s0 = sm.process(IMUSample(timestamp: 0.00, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0))
        try expectEqual(s0.state, .idle)

        // Brief spike shorter than 0.20s debounce should not enter `.moving`.
        _ = sm.process(IMUSample(timestamp: 0.04, userAccelX: 0.25, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0))
        let s2 = sm.process(IMUSample(timestamp: 0.16, userAccelX: 0.25, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0))
        try expectEqual(s2.state, .idle, "0.12s spike must remain idle")

        // Dropping back below threshold resets debounce.
        let s3 = sm.process(IMUSample(timestamp: 0.20, userAccelX: 0.02, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0))
        try expectEqual(s3.state, .idle)
        try expect(!s3.shouldTrigger, "must not trigger")
    }

    static func testFullLifecycleAccelMoveSettleCooldownIdle() throws {
        var sm = MotionStateMachine()
        let dt = 0.04 // 25 Hz
        var t = 0.0

        // Idle start
        _ = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0))

        // Move for 0.36s with linearAccel = 0.25g and yaw rotating +45 deg total.
        var lastUpdate = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0))
        for step in 1...9 {
            t = Double(step) * dt
            let yawRad = (Double(step) / 9.0) * (.pi / 4.0)
            lastUpdate = sm.process(IMUSample(timestamp: t, userAccelX: 0.25, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: yawRad))
        }
        try expectEqual(lastUpdate.state, .moving, "should enter moving after >= 0.20s above 0.15g")
        try expectApprox(lastUpdate.yawDeltaDeg, 45.0, tolerance: 0.2, "yaw delta during move")
        try expect(!lastUpdate.shouldTrigger, "must not trigger while moving")

        // Stationary for 1.16s -> still moving (not yet 1.20s settled).
        for step in 10...38 {
            t = Double(step) * dt
            lastUpdate = sm.process(IMUSample(timestamp: t, userAccelX: 0.01, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: .pi / 4.0))
        }
        try expectEqual(lastUpdate.state, .moving, "1.12s stationary should still be moving")
        try expect(!lastUpdate.shouldTrigger, "should not trigger before 1.2s stationary")

        // Stationary at 1.20s -> triggers `.settled` exactly once!
        var triggerCount = 0
        var triggeredYaw = 0.0
        for step in 39...42 {
            t = Double(step) * dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: .pi / 4.0))
            if u.shouldTrigger {
                triggerCount += 1
                triggeredYaw = u.yawDeltaDeg
                try expectEqual(u.state, .settled)
            }
        }
        try expectEqual(triggerCount, 1, "must trigger exactly once on settle")
        try expectApprox(triggeredYaw, 45.0, tolerance: 0.2, "triggered yaw must match accumulated rotation")

        // Following tick should be in cooldown.
        t += dt
        let cooldownUpdate = sm.process(IMUSample(timestamp: t, userAccelX: 0.5, userAccelY: 0, userAccelZ: 0, gyroX: 1.5, gyroY: 0, gyroZ: 0, yawRad: 0))
        try expectEqual(cooldownUpdate.state, .cooldown, "motion during cooldown must be ignored")
        try expect(!cooldownUpdate.shouldTrigger, "must not retrigger during cooldown")
        try expect(cooldownUpdate.cooldownRemaining > 2.5, "cooldown remaining should be near 3.0s")

        // Advance past 3.0s cooldown -> returns to idle.
        t += 3.1
        let idleUpdate = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0))
        try expectEqual(idleUpdate.state, .idle, "must return to idle after 3.0s cooldown")
        try expectApprox(idleUpdate.yawDeltaDeg, 0.0, tolerance: 1e-6, "yaw delta resets on idle")
    }

    static func testGyroTriggerAndYawWrapAround() throws {
        var sm = MotionStateMachine()
        // Cross from +170° to -170° -> shortest delta is +20°, NOT -340°.
        let startRad = 170.0 * .pi / 180.0
        let endRad = -170.0 * .pi / 180.0

        _ = sm.process(IMUSample(timestamp: 0.0, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: startRad))
        _ = sm.process(IMUSample(timestamp: 0.1, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0.9, yawRad: startRad + (10.0 * .pi / 180.0)))
        let u2 = sm.process(IMUSample(timestamp: 0.32, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0.9, yawRad: endRad))
        try expectEqual(u2.state, .moving, "gyro > 0.6 rad/s for >= 0.2s must enter moving")
        try expectApprox(u2.yawDeltaDeg, 20.0, tolerance: 0.1, "yaw wrap across ±180° must yield +20°")

        // Resume motion before settle completes resets stationary timer.
        _ = sm.process(IMUSample(timestamp: 0.40, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: endRad))
        let uInterrupted = sm.process(IMUSample(timestamp: 1.40, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: endRad))
        try expectEqual(uInterrupted.state, .moving, "1.0s stationary not settled yet")
        _ = sm.process(IMUSample(timestamp: 1.45, userAccelX: 0.3, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: endRad))
        let uAfterResume = sm.process(IMUSample(timestamp: 1.65, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: endRad))
        try expectEqual(uAfterResume.state, .moving, "brief resume must reset settle timer")
        try expect(!uAfterResume.shouldTrigger)

        _ = sm.process(IMUSample(timestamp: 2.84, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: endRad))
        let uSettled = sm.process(IMUSample(timestamp: 2.86, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: endRad))
        try expectEqual(uSettled.state, .settled)
        try expect(uSettled.shouldTrigger)
        try expectApprox(uSettled.yawDeltaDeg, 20.0, tolerance: 0.1)
    }

    static func testWireProtocolRoundTripAndFragmentedStream() throws {
        // 1. TriggerEmit frame
        let trigger = TriggerEmitMessage(delayMs: 120, boostVolume: true, targetVolume: 0.85, gain: 0.55)
        let triggerFrame = try WireCodec.encode(trigger)

        // Verify 4-byte big-endian length prefix.
        let headerLenBE =
            (UInt32(triggerFrame[0]) << 24) |
            (UInt32(triggerFrame[1]) << 16) |
            (UInt32(triggerFrame[2]) << 8) |
            UInt32(triggerFrame[3])
        try expectEqual(Int(headerLenBE) + 4, triggerFrame.count, "header length prefix must match body")

        // 2. AnalyzePCM with raw little-endian Float32 payload
        let pcmSamples: [Float] = [0.0, 0.25, -0.5, 0.875, -1.0]
        let analyzeFrame = try WireCodec.encodeAnalyzePCM(
            samples: pcmSamples,
            sampleRate: 48_000.0,
            yawDeltaDeg: -12.5,
            pitchDeg: 9.0,
            altitudeDeltaM: 0.28
        )

        // Feed both frames into WireFrameDecoder fragmented byte-by-byte.
        var combined = Data()
        combined.append(triggerFrame)
        combined.append(analyzeFrame)

        var decoder = WireFrameDecoder()
        var decodedFrames: [WireFrame] = []
        for idx in stride(from: 0, to: combined.count, by: 3) {
            let end = min(idx + 3, combined.count)
            decoder.append(combined.subdata(in: idx..<end))
            decodedFrames.append(contentsOf: try decoder.drainFrames())
        }
        try expectEqual(decodedFrames.count, 2, "must decode exactly 2 fragmented frames")

        let msg1 = try WireCodec.decodeIPadMessage(from: decodedFrames[0])
        try expectEqual(msg1, .triggerEmit(trigger))

        let msg2 = try WireCodec.decodeIPadMessage(from: decodedFrames[1])
        guard case .analyzePCM(let header, let payload) = msg2 else {
            throw AssertionFailure(description: "Expected analyze_pcm message")
        }
        try expectEqual(header.sampleRate, 48_000.0)
        try expectEqual(header.yawDeltaDeg, -12.5)
        try expectEqual(header.pitchDeg, 9.0)
        try expectEqual(header.altitudeDeltaM, 0.28)
        try expectEqual(header.payloadBytes, pcmSamples.count * 4)

        let roundTrippedPCM = try WireCodec.decodePCMFloat32LE(payload)
        try expectEqual(roundTrippedPCM, pcmSamples, "PCM Float32 LE round-trip mismatch")

        // 3. Mac -> iPad messages
        let ackData = try WireCodec.encode(EmitAckMessage(ok: true, device: "MacBook Pro Speakers"))
        let resultMsg = MeasureResultMessage(
            position: .top,
            confidence: 0.92,
            deltaMs: -0.02,
            deltaSamples: -1.0,
            pathDiffCm: -0.7,
            snrLeft: 580.0,
            snrRight: 540.0,
            validPairs: 3,
            sidecarMoved: true,
            verticalPosition: .above,
            verticalSource: "pitch+barometer",
            pitchDeg: 9.0,
            altitudeDeltaM: 0.28
        )
        let resultData = try WireCodec.encode(resultMsg)
        let remoteData = try WireCodec.encode(RemoteTriggerMessage())

        var macDecoder = WireFrameDecoder()
        macDecoder.append(ackData)
        macDecoder.append(resultData)
        macDecoder.append(remoteData)
        let macFrames = try macDecoder.drainFrames()
        try expectEqual(macFrames.count, 3)

        let mac0 = try WireCodec.decodeMacMessage(from: macFrames[0])
        let mac1 = try WireCodec.decodeMacMessage(from: macFrames[1])
        let mac2 = try WireCodec.decodeMacMessage(from: macFrames[2])

        try expectEqual(mac0, .emitAck(EmitAckMessage(ok: true, device: "MacBook Pro Speakers")))
        try expectEqual(mac1, .measureResult(resultMsg))
        try expectEqual(mac2, .remoteTrigger(RemoteTriggerMessage()))
    }
    static func testPitchAndBarometerTracking() throws {
        var sm = MotionStateMachine()
        // Baseline on desk: leaned back 45°, alt = 0.0m
        let u0 = sm.process(IMUSample(timestamp: 0.0, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0, pitchDeg: 45.0, altitudeM: 0.0))
        try expectEqual(u0.state, .idle)
        try expectApprox(u0.pitchDeg ?? -999, 45.0, tolerance: 0.1)

        // Pick up and move upward +0.32m onto an upright stand (pitch ~8°)
        for step in 1...8 {
            let t = Double(step) * 0.04
            _ = sm.process(IMUSample(timestamp: t, userAccelX: 0.3, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0, pitchDeg: 8.0, altitudeM: 0.32))
        }
        // Settle for 1.24s at +0.32m, pitch ~8°
        var settled: MotionUpdate?
        for step in 9...42 {
            let t = Double(step) * 0.04
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0, pitchDeg: 8.0, altitudeM: 0.32))
            if u.shouldTrigger { settled = u }
        }
        guard let trig = settled else {
            throw AssertionFailure(description: "Expected settle trigger")
        }
        try expectApprox(trig.altitudeDeltaM ?? -999, 0.32, tolerance: 0.01, "barometer delta")
        try expect((trig.pitchDeg ?? 99) < 12.0, "pitch should converge near 8°")
    }
}

#if canImport(XCTest)
final class MotionStateMachineTests: XCTestCase {
    func testShortMotionSpikeIgnored() throws {
        try SharedTests.testShortMotionSpikeIgnored()
    }

    func testFullLifecycleAccelMoveSettleCooldownIdle() throws {
        try SharedTests.testFullLifecycleAccelMoveSettleCooldownIdle()
    }

    func testGyroTriggerAndYawWrapAround() throws {
        try SharedTests.testGyroTriggerAndYawWrapAround()
    }

    func testWireProtocolRoundTripAndFragmentedStream() throws {
        try SharedTests.testWireProtocolRoundTripAndFragmentedStream()
    }

    func testPitchAndBarometerTracking() throws {
        try SharedTests.testPitchAndBarometerTracking()
    }
}
#endif

#if STANDALONE_TEST_RUNNER
@main
struct StandaloneTestRunner {
    static func main() {
        let suite: [(String, () throws -> Void)] = [
            ("testShortMotionSpikeIgnored", SharedTests.testShortMotionSpikeIgnored),
            ("testFullLifecycleAccelMoveSettleCooldownIdle", SharedTests.testFullLifecycleAccelMoveSettleCooldownIdle),
            ("testGyroTriggerAndYawWrapAround", SharedTests.testGyroTriggerAndYawWrapAround),
            ("testWireProtocolRoundTripAndFragmentedStream", SharedTests.testWireProtocolRoundTripAndFragmentedStream),
            ("testPitchAndBarometerTracking", SharedTests.testPitchAndBarometerTracking),
        ]

        var passed = 0
        for (name, body) in suite {
            do {
                try body()
                passed += 1
                print("PASS: \(name)")
            } catch {
                print("FAIL: \(name) -> \(error)")
                exit(1)
            }
        }
        print("All \(passed)/\(suite.count) tests passed.")
    }
}
#endif
