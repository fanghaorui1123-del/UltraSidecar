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

    static func testWireProtocolMeasurementIDAndEmitErrorRoundTrip() throws {
        try expectEqual(WireProtocol.maxPayloadBytes, 4 * 1024 * 1024, "maxPayloadBytes must match 4 MiB contract")

        let id = "550E8400-E29B-41D4-A716-446655440000"
        let trigger = TriggerEmitMessage(
            measurementID: id,
            delayMs: 120,
            boostVolume: true,
            targetVolume: 0.85,
            gain: 0.55
        )
        let analyzeFrame = try WireCodec.encodeAnalyzePCM(
            samples: [0.125, -0.375, 0.75, -0.125],
            sampleRate: 48_000.0,
            yawDeltaDeg: 24.5,
            pitchDeg: -6.0,
            altitudeDeltaM: 0.31,
            measurementID: id
        )

        var ipadDecoder = WireFrameDecoder()
        ipadDecoder.append(try WireCodec.encode(trigger))
        ipadDecoder.append(analyzeFrame)
        let ipadFrames = try ipadDecoder.drainFrames()
        try expectEqual(ipadFrames.count, 2)

        let decodedTrigger = try WireCodec.decodeIPadMessage(from: ipadFrames[0])
        try expectEqual(decodedTrigger, .triggerEmit(trigger))
        if case .triggerEmit(let msg) = decodedTrigger {
            try expectEqual(msg.measurementID, id)
        }

        let decodedAnalyze = try WireCodec.decodeIPadMessage(from: ipadFrames[1])
        guard case .analyzePCM(let analyzeHeader, _) = decodedAnalyze else {
            throw AssertionFailure(description: "Expected analyze_pcm")
        }
        try expectEqual(analyzeHeader.measurementID, id)

        let rejectedAck = EmitAckMessage(
            measurementID: id,
            ok: false,
            device: "External Headphones",
            error: "Built-in speakers unavailable"
        )
        let correlatedResult = MeasureResultMessage(
            measurementID: id,
            position: .right,
            confidence: 0.91,
            deltaMs: 0.42,
            deltaSamples: 20.2,
            pathDiffCm: 14.4,
            snrLeft: 320.0,
            snrRight: 490.0,
            validPairs: 3,
            sidecarMoved: true,
            verticalPosition: .level,
            verticalSource: "pitch",
            pitchDeg: 22.0,
            altitudeDeltaM: 0.01
        )

        var macDecoder = WireFrameDecoder()
        macDecoder.append(try WireCodec.encode(rejectedAck))
        macDecoder.append(try WireCodec.encode(correlatedResult))
        let macFrames = try macDecoder.drainFrames()
        try expectEqual(macFrames.count, 2)

        let decodedAck = try WireCodec.decodeMacMessage(from: macFrames[0])
        try expectEqual(decodedAck, .emitAck(rejectedAck))
        if case .emitAck(let ack) = decodedAck {
            try expectEqual(ack.measurementID, id)
            try expectEqual(ack.ok, false)
            try expectEqual(ack.error, "Built-in speakers unavailable")
        }

        let decodedResult = try WireCodec.decodeMacMessage(from: macFrames[1])
        try expectEqual(decodedResult, .measureResult(correlatedResult))
        if case .measureResult(let res) = decodedResult {
            try expectEqual(res.measurementID, id)
        }

        // Legacy JSON without measurementID / error must decode cleanly as nil.
        let legacyAckJSON = Data(#"{"type":"emit_ack","ok":true,"device":"MacBook Pro","payloadBytes":0}"#.utf8)
        let legacyAck = try WireCodec.decodeMacMessage(from: WireFrame(headerData: legacyAckJSON))
        if case .emitAck(let ack) = legacyAck {
            try expectEqual(ack.measurementID, nil)
            try expectEqual(ack.error, nil)
            try expectEqual(ack.ok, true)
        } else {
            throw AssertionFailure(description: "Expected legacy emit_ack")
        }

        // Oversized payload (> 4 MiB) must be rejected.
        let oversizedJSON = Data(#"{"type":"analyze_pcm","payloadBytes":4194305}"#.utf8)
        var didRejectOversized = false
        do {
            _ = try WireCodec.peekEnvelope(from: oversizedJSON)
        } catch WireProtocolError.payloadTooLarge(4_194_305) {
            didRejectOversized = true
        }
        try expect(didRejectOversized, "payload > 4 MiB must throw payloadTooLarge")

        // Sidecar-attached remote_trigger & background client_status round-trip
        let sidecarTrigger = RemoteTriggerMessage(
            triggerReason: "sidecar_attached",
            sidecarActive: true,
            preferQuietEmit: true
        )
        let clientStatus = ClientStatusMessage(appState: "background", wantsSidecarCheck: true)
        var rtDec = WireFrameDecoder()
        rtDec.append(try WireCodec.encode(sidecarTrigger))
        let rtFrames = try rtDec.drainFrames()
        try expectEqual(rtFrames.count, 1)
        try expectEqual(try WireCodec.decodeMacMessage(from: rtFrames[0]), .remoteTrigger(sidecarTrigger))

        var csDec = WireFrameDecoder()
        csDec.append(try WireCodec.encode(clientStatus))
        let csFrames = try csDec.drainFrames()
        try expectEqual(csFrames.count, 1)
        try expectEqual(try WireCodec.decodeIPadMessage(from: csFrames[0]), .clientStatus(clientStatus))
    }

    static func testMotionDuringCooldownTriggersFollowUpMeasurement() throws {
        var sm = MotionStateMachine()
        let dt = 0.04
        var t = 0.0

        // Baseline idle at yaw = 0°, altitude = 0.0m.
        _ = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0, altitudeM: 0.0))

        // Move #1: rotate +30° to left over 0.32s.
        let firstYawRad = 30.0 * .pi / 180.0
        for step in 1...8 {
            t += dt
            let yaw = (Double(step) / 8.0) * firstYawRad
            _ = sm.process(IMUSample(timestamp: t, userAccelX: 0.28, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: yaw, altitudeM: 0.0))
        }

        // Settle for 1.24s -> first trigger fires.
        var firstTrigger: MotionUpdate?
        for _ in 1...31 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: firstYawRad, altitudeM: 0.0))
            if u.shouldTrigger {
                firstTrigger = u
            }
        }
        guard let trig1 = firstTrigger else {
            throw AssertionFailure(description: "Expected first settle trigger")
        }
        try expectApprox(trig1.yawDeltaDeg, 30.0, tolerance: 0.2, "first move yaw")

        // Enter cooldown and stay still for 0.60s (15 samples).
        for _ in 1...15 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: firstYawRad, altitudeM: 0.0))
            try expectEqual(u.state, .cooldown)
            try expect(!u.shouldTrigger)
        }

        // Rapid reposition DURING cooldown: move for 0.40s (10 samples) rotating -50° (from +30° to -20°) and +0.25m up.
        let secondYawRad = -20.0 * .pi / 180.0
        for step in 1...10 {
            t += dt
            let frac = Double(step) / 10.0
            let yaw = firstYawRad + frac * (secondYawRad - firstYawRad)
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0.32, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: yaw, altitudeM: 0.25 * frac))
            try expectEqual(u.state, .cooldown, "must remain in cooldown while timer active")
            try expect(!u.shouldTrigger, "must not trigger during cooldown")
        }

        // Set down on desk for the rest of cooldown (~2.0s = 50 samples -> total 75 * 0.04s = 3.00s).
        var postCooldownUpdate: MotionUpdate?
        for _ in 1...52 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: secondYawRad, altitudeM: 0.25))
            try expect(!u.shouldTrigger, "must not trigger immediately upon leaving cooldown")
            if u.state != .cooldown {
                postCooldownUpdate = u
                break
            }
        }

        guard let enteredMoving = postCooldownUpdate else {
            throw AssertionFailure(description: "Expected cooldown to expire and transition to .moving")
        }
        try expectEqual(enteredMoving.state, .moving, "motion during cooldown must transition to .moving on cooldown expiry")
        try expectApprox(enteredMoving.yawDeltaDeg, -50.0, tolerance: 0.2, "follow-up move must cleanly track cooldown yaw delta without move #1 carryover")
        try expectApprox(enteredMoving.altitudeDeltaM ?? -999, 0.25, tolerance: 0.01, "follow-up move altitude delta")

        // Before 1.20s of post-cooldown stillness (e.g. 25 samples = 1.00s), must still be .moving.
        for _ in 1...25 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: secondYawRad, altitudeM: 0.25))
            try expectEqual(u.state, .moving)
            try expect(!u.shouldTrigger, "fresh stationary timer must wait full 1.20s after cooldown")
        }

        // Completing 1.20s post-cooldown stillness fires the follow-up measurement!
        var secondTrigger: MotionUpdate?
        for _ in 1...8 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: secondYawRad, altitudeM: 0.25))
            if u.shouldTrigger {
                secondTrigger = u
            }
        }
        guard let trig2 = secondTrigger else {
            throw AssertionFailure(description: "Expected follow-up settle trigger after cooldown move")
        }
        try expectEqual(trig2.state, .settled)
        try expectApprox(trig2.yawDeltaDeg, -50.0, tolerance: 0.2, "follow-up triggered yaw")
    }

    static func testLargeTimestampGapDuringMovingResetsStationaryTimer() throws {
        var sm = MotionStateMachine()
        let dt = 0.04
        var t = 0.0

        // Seed smoothed pitchDeg = 22.0°.
        _ = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: 0, pitchDeg: 22.0))

        // Enter .moving over 0.32s with +25° yaw.
        let targetYaw = 25.0 * .pi / 180.0
        var movingUpdate: MotionUpdate?
        for step in 1...8 {
            t += dt
            let yaw = (Double(step) / 8.0) * targetYaw
            movingUpdate = sm.process(IMUSample(timestamp: t, userAccelX: 0.25, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: yaw, pitchDeg: 22.0))
        }
        try expectEqual(movingUpdate?.state, .moving)

        // Start settling for 0.48s (12 samples < 1.20s).
        for _ in 1...12 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: targetYaw, pitchDeg: 22.0))
            try expectEqual(u.state, .moving)
            try expect(!u.shouldTrigger)
        }

        // Simulate a 2.5s app suspension / timestamp gap (> 1.5s) while stationary.
        t += 2.5
        let afterGap = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: targetYaw, pitchDeg: 22.0))
        try expectEqual(afterGap.state, .moving, "must remain .moving across timestamp gap")
        try expect(!afterGap.shouldTrigger, "must NOT falsely fire .settled across >1.5s suspension gap")
        try expectApprox(afterGap.stationaryDuration, 0.0, tolerance: 1e-6, "stationary timer must reset to 0 after gap")
        try expectApprox(afterGap.pitchDeg ?? -999, 22.0, tolerance: 0.5, "smoothed pitchDeg must be preserved across gap")

        // 1.00s (25 samples) after resume is still < 1.20s -> must NOT settle yet.
        for _ in 1...25 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: targetYaw, pitchDeg: 22.0))
            try expectEqual(u.state, .moving)
            try expect(!u.shouldTrigger)
        }

        // Completing >= 1.20s of continuous post-resume stillness triggers .settled cleanly.
        var settledAfterGap: MotionUpdate?
        for _ in 1...8 {
            t += dt
            let u = sm.process(IMUSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0, gyroX: 0, gyroY: 0, gyroZ: 0, yawRad: targetYaw, pitchDeg: 22.0))
            if u.shouldTrigger {
                settledAfterGap = u
            }
        }
        guard let settled = settledAfterGap else {
            throw AssertionFailure(description: "Expected settle trigger after genuine 1.20s post-gap stillness")
        }
        try expectEqual(settled.state, .settled)
        try expectApprox(settled.yawDeltaDeg, 25.0, tolerance: 0.2)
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

    func testWireProtocolMeasurementIDAndEmitErrorRoundTrip() throws {
        try SharedTests.testWireProtocolMeasurementIDAndEmitErrorRoundTrip()
    }

    func testMotionDuringCooldownTriggersFollowUpMeasurement() throws {
        try SharedTests.testMotionDuringCooldownTriggersFollowUpMeasurement()
    }

    func testLargeTimestampGapDuringMovingResetsStationaryTimer() throws {
        try SharedTests.testLargeTimestampGapDuringMovingResetsStationaryTimer()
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
            ("testWireProtocolMeasurementIDAndEmitErrorRoundTrip", SharedTests.testWireProtocolMeasurementIDAndEmitErrorRoundTrip),
            ("testMotionDuringCooldownTriggersFollowUpMeasurement", SharedTests.testMotionDuringCooldownTriggersFollowUpMeasurement),
            ("testLargeTimestampGapDuringMovingResetsStationaryTimer", SharedTests.testLargeTimestampGapDuringMovingResetsStationaryTimer),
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
