import Foundation

/// A single IMU sample expressed in CoreMotion units (`g` for user acceleration, `rad/s` for gyro, `rad` for yaw).
public struct IMUSample: Sendable, Equatable {
    public let timestamp: TimeInterval
    public let userAccelX: Double
    public let userAccelY: Double
    public let userAccelZ: Double
    public let gyroX: Double
    public let gyroY: Double
    public let gyroZ: Double
    /// Yaw angle in radians from `CMAttitudeReferenceFrameXArbitraryZVertical` (pure gyro + accel, no magnetometer).
    public let yawRad: Double
    /// Orientation-independent screen tilt in degrees (`0°` = vertical, `+90°` = flat face-up, negative = forward-tilted).
    public let pitchDeg: Double?
    /// Relative barometer altitude in meters from `CMAltimeter` (optional).
    public let altitudeM: Double?

    public init(
        timestamp: TimeInterval,
        userAccelX: Double,
        userAccelY: Double,
        userAccelZ: Double,
        gyroX: Double,
        gyroY: Double,
        gyroZ: Double,
        yawRad: Double,
        pitchDeg: Double? = nil,
        altitudeM: Double? = nil
    ) {
        self.timestamp = timestamp
        self.userAccelX = userAccelX
        self.userAccelY = userAccelY
        self.userAccelZ = userAccelZ
        self.gyroX = gyroX
        self.gyroY = gyroY
        self.gyroZ = gyroZ
        self.yawRad = yawRad
        self.pitchDeg = pitchDeg
        self.altitudeM = altitudeM
    }

    public var linearAccelMagnitudeG: Double {
        (userAccelX * userAccelX + userAccelY * userAccelY + userAccelZ * userAccelZ).squareRoot()
    }

    public var gyroMagnitudeRadPerSec: Double {
        (gyroX * gyroX + gyroY * gyroY + gyroZ * gyroZ).squareRoot()
    }
}

public enum MotionState: String, Sendable, Equatable {
    case idle
    case moving
    case settled
    case cooldown

    public var displayTitle: String {
        switch self {
        case .idle:
            return "静止"
        case .moving:
            return "移动中"
        case .settled:
            return "已放稳"
        case .cooldown:
            return "冷却中"
        }
    }
}

public struct MotionConfig: Sendable, Equatable {
    /// Linear acceleration magnitude threshold in `g`.
    public var linearAccelThresholdG: Double
    /// Gyro angular speed magnitude threshold in `rad/s`.
    public var gyroThresholdRadPerSec: Double
    /// Minimum continuous motion duration before entering `.moving`.
    public var motionDebounceDuration: TimeInterval
    /// Continuous stationary duration required to transition `.moving` -> `.settled`.
    public var settleDuration: TimeInterval
    /// Cooldown duration after emitting a trigger before returning to `.idle`.
    public var cooldownDuration: TimeInterval

    public init(
        linearAccelThresholdG: Double = 0.15,
        gyroThresholdRadPerSec: Double = 0.6,
        motionDebounceDuration: TimeInterval = 0.20,
        settleDuration: TimeInterval = 1.20,
        cooldownDuration: TimeInterval = 3.00
    ) {
        self.linearAccelThresholdG = linearAccelThresholdG
        self.gyroThresholdRadPerSec = gyroThresholdRadPerSec
        self.motionDebounceDuration = motionDebounceDuration
        self.settleDuration = settleDuration
        self.cooldownDuration = cooldownDuration
    }
}

public struct MotionUpdate: Sendable, Equatable {
    public let state: MotionState
    /// `true` on the single update where the machine enters `.settled` and requests an ultrasonic measurement.
    public let shouldTrigger: Bool
    /// Accumulated relative yaw angle in degrees since motion began (normalized with wrap-around protection).
    public let yawDeltaDeg: Double
    /// Latest screen tilt angle in degrees (`0°` = vertical, positive = leaned back facing up).
    public let pitchDeg: Double?
    /// Relative elevation change in meters since motion began (from barometer when available).
    public let altitudeDeltaM: Double?
    public let linearAccelG: Double
    public let gyroRadPerSec: Double
    public let motionDuration: TimeInterval
    public let stationaryDuration: TimeInterval
    public let cooldownRemaining: TimeInterval
}

/// Pure, hardware-independent IMU motion trigger state machine.
///
/// State transitions:
/// `idle` -> (`|linearAccel| > 0.15g` or `|gyro| > 0.6 rad/s` for >= `0.20s`)
/// -> `moving` (accumulates relative yaw `yawDeltaDeg`)
/// -> (stationary for `1.20s`)
/// -> `settled` (emits `shouldTrigger = true` with `yawDeltaDeg`)
/// -> `cooldown` (`3.00s`)
/// -> `idle`
public struct MotionStateMachine: Sendable {
    /// Maximum allowed interval between consecutive IMU samples before treating the gap
    /// as an app suspension / background pause and resetting active timers.
    public static let maxSampleGapSeconds: TimeInterval = 1.5

    public let config: MotionConfig

    public private(set) var state: MotionState = .idle
    public private(set) var yawDeltaDeg: Double = 0.0
    public private(set) var pitchDeg: Double?
    public private(set) var altitudeDeltaM: Double?
    public private(set) var motionDuringCooldown = false

    private var motionStartTime: TimeInterval?
    private var stationaryStartTime: TimeInterval?
    private var settledTime: TimeInterval?
    private var previousYawRad: Double?
    private var baselineAltitudeM: Double?
    private var motionStartAltitudeM: Double?
    private var lastTimestamp: TimeInterval?
    private var cooldownYawDeltaDeg: Double = 0.0
    private var cooldownStartAltitudeM: Double?
    private var cooldownAltitudeDeltaM: Double?

    public init(config: MotionConfig = MotionConfig()) {
        self.config = config
    }

    public mutating func reset() {
        state = .idle
        yawDeltaDeg = 0.0
        pitchDeg = nil
        altitudeDeltaM = nil
        motionDuringCooldown = false
        motionStartTime = nil
        stationaryStartTime = nil
        settledTime = nil
        previousYawRad = nil
        baselineAltitudeM = nil
        motionStartAltitudeM = nil
        lastTimestamp = nil
        cooldownYawDeltaDeg = 0.0
        cooldownStartAltitudeM = nil
        cooldownAltitudeDeltaM = nil
    }

    public mutating func process(_ sample: IMUSample) -> MotionUpdate {
        let accelMag = sample.linearAccelMagnitudeG
        let gyroMag = sample.gyroMagnitudeRadPerSec
        let isAboveThreshold =
            accelMag > config.linearAccelThresholdG ||
            gyroMag > config.gyroThresholdRadPerSec

        // Reject out-of-order timestamps without corrupting accumulated timers.
        if let lastTimestamp, sample.timestamp < lastTimestamp {
            return MotionUpdate(
                state: state,
                shouldTrigger: false,
                yawDeltaDeg: yawDeltaDeg,
                pitchDeg: pitchDeg,
                altitudeDeltaM: altitudeDeltaM,
                linearAccelG: accelMag,
                gyroRadPerSec: gyroMag,
                motionDuration: 0,
                stationaryDuration: 0,
                cooldownRemaining: cooldownRemaining(at: lastTimestamp)
            )
        }

        let hadLargeTimestampGap: Bool
        if let previousTimestamp = lastTimestamp,
           sample.timestamp - previousTimestamp > Self.maxSampleGapSeconds {
            hadLargeTimestampGap = true
        } else {
            hadLargeTimestampGap = false
        }
        lastTimestamp = sample.timestamp

        if let samplePitch = sample.pitchDeg, samplePitch.isFinite {
            if let current = pitchDeg {
                pitchDeg = current * 0.75 + samplePitch * 0.25
            } else {
                pitchDeg = samplePitch
            }
        }

        if hadLargeTimestampGap {
            handleTimestampGap(for: sample)
        }

        switch state {
        case .idle:
            if isAboveThreshold {
                if motionStartTime == nil {
                    motionStartTime = sample.timestamp
                    motionStartAltitudeM = baselineAltitudeM ?? sample.altitudeM
                    altitudeDeltaM = nil
                    if let previousYawRad {
                        yawDeltaDeg = Self.wrappedAngleDeltaRadians(from: previousYawRad, to: sample.yawRad) * (180.0 / .pi)
                    } else {
                        yawDeltaDeg = 0.0
                    }
                    previousYawRad = sample.yawRad
                } else {
                    accumulateYaw(to: sample.yawRad)
                    updateAltitudeDelta(current: sample.altitudeM)
                }

                let motionDuration = sample.timestamp - (motionStartTime ?? sample.timestamp)
                if motionDuration >= config.motionDebounceDuration {
                    state = .moving
                    stationaryStartTime = nil
                }

                return MotionUpdate(
                    state: state,
                    shouldTrigger: false,
                    yawDeltaDeg: yawDeltaDeg,
                    pitchDeg: pitchDeg,
                    altitudeDeltaM: altitudeDeltaM,
                    linearAccelG: accelMag,
                    gyroRadPerSec: gyroMag,
                    motionDuration: motionDuration,
                    stationaryDuration: 0,
                    cooldownRemaining: 0
                )
            } else {
                motionStartTime = nil
                motionStartAltitudeM = nil
                previousYawRad = sample.yawRad
                yawDeltaDeg = 0.0
                if let alt = sample.altitudeM, alt.isFinite {
                    baselineAltitudeM = alt
                }
                altitudeDeltaM = nil
                return MotionUpdate(
                    state: .idle,
                    shouldTrigger: false,
                    yawDeltaDeg: 0.0,
                    pitchDeg: pitchDeg,
                    altitudeDeltaM: nil,
                    linearAccelG: accelMag,
                    gyroRadPerSec: gyroMag,
                    motionDuration: 0,
                    stationaryDuration: 0,
                    cooldownRemaining: 0
                )
            }

        case .moving:
            accumulateYaw(to: sample.yawRad)
            updateAltitudeDelta(current: sample.altitudeM)
            let motionDuration = sample.timestamp - (motionStartTime ?? sample.timestamp)

            if isAboveThreshold {
                stationaryStartTime = nil
                return MotionUpdate(
                    state: .moving,
                    shouldTrigger: false,
                    yawDeltaDeg: yawDeltaDeg,
                    pitchDeg: pitchDeg,
                    altitudeDeltaM: altitudeDeltaM,
                    linearAccelG: accelMag,
                    gyroRadPerSec: gyroMag,
                    motionDuration: motionDuration,
                    stationaryDuration: 0,
                    cooldownRemaining: 0
                )
            } else {
                if stationaryStartTime == nil {
                    stationaryStartTime = sample.timestamp
                }
                let stationaryDuration = sample.timestamp - (stationaryStartTime ?? sample.timestamp)

                if stationaryDuration >= config.settleDuration {
                    state = .settled
                    settledTime = sample.timestamp
                    motionDuringCooldown = false
                    cooldownYawDeltaDeg = 0.0
                    cooldownStartAltitudeM = nil
                    cooldownAltitudeDeltaM = nil
                    let finalYawDelta = yawDeltaDeg
                    let finalAltDelta = altitudeDeltaM
                    if let alt = sample.altitudeM, alt.isFinite {
                        baselineAltitudeM = alt
                    }
                    return MotionUpdate(
                        state: .settled,
                        shouldTrigger: true,
                        yawDeltaDeg: finalYawDelta,
                        pitchDeg: pitchDeg,
                        altitudeDeltaM: finalAltDelta,
                        linearAccelG: accelMag,
                        gyroRadPerSec: gyroMag,
                        motionDuration: motionDuration,
                        stationaryDuration: stationaryDuration,
                        cooldownRemaining: config.cooldownDuration
                    )
                }

                return MotionUpdate(
                    state: .moving,
                    shouldTrigger: false,
                    yawDeltaDeg: yawDeltaDeg,
                    pitchDeg: pitchDeg,
                    altitudeDeltaM: altitudeDeltaM,
                    linearAccelG: accelMag,
                    gyroRadPerSec: gyroMag,
                    motionDuration: motionDuration,
                    stationaryDuration: stationaryDuration,
                    cooldownRemaining: 0
                )
            }

        case .settled:
            // Transition immediately into cooldown on the sample following settlement.
            state = .cooldown
            return handleCooldownSample(
                sample,
                accelMag: accelMag,
                gyroMag: gyroMag,
                isAboveThreshold: isAboveThreshold
            )

        case .cooldown:
            return handleCooldownSample(
                sample,
                accelMag: accelMag,
                gyroMag: gyroMag,
                isAboveThreshold: isAboveThreshold
            )
        }
    }

    private mutating func handleTimestampGap(for sample: IMUSample) {
        switch state {
        case .idle:
            motionStartTime = nil
            motionStartAltitudeM = nil
            altitudeDeltaM = nil
            yawDeltaDeg = 0.0
            previousYawRad = sample.yawRad
            if let alt = sample.altitudeM, alt.isFinite {
                baselineAltitudeM = alt
            }

        case .moving:
            // Reset stationary and motion duration timers so suspended time is never counted as continuous stillness.
            stationaryStartTime = nil
            motionStartTime = sample.timestamp
            previousYawRad = sample.yawRad

        case .settled, .cooldown:
            // Clear stale pre-suspension cooldown motion; if cooldown has not yet elapsed, remaining wall-clock time is preserved.
            motionDuringCooldown = false
            cooldownYawDeltaDeg = 0.0
            cooldownStartAltitudeM = nil
            cooldownAltitudeDeltaM = nil
            previousYawRad = sample.yawRad
        }
    }

    private mutating func handleCooldownSample(
        _ sample: IMUSample,
        accelMag: Double,
        gyroMag: Double,
        isAboveThreshold: Bool
    ) -> MotionUpdate {
        if isAboveThreshold {
            if !motionDuringCooldown {
                motionDuringCooldown = true
                cooldownStartAltitudeM = baselineAltitudeM ?? sample.altitudeM
                cooldownAltitudeDeltaM = nil
                if let prev = previousYawRad {
                    cooldownYawDeltaDeg = Self.wrappedAngleDeltaRadians(from: prev, to: sample.yawRad) * (180.0 / .pi)
                } else {
                    cooldownYawDeltaDeg = 0.0
                }
            } else if let prev = previousYawRad {
                cooldownYawDeltaDeg += Self.wrappedAngleDeltaRadians(from: prev, to: sample.yawRad) * (180.0 / .pi)
            }
            previousYawRad = sample.yawRad
            if let alt = sample.altitudeM, alt.isFinite, let startAlt = cooldownStartAltitudeM {
                cooldownAltitudeDeltaM = alt - startAlt
            }
        } else if motionDuringCooldown {
            if let prev = previousYawRad {
                cooldownYawDeltaDeg += Self.wrappedAngleDeltaRadians(from: prev, to: sample.yawRad) * (180.0 / .pi)
            }
            previousYawRad = sample.yawRad
            if let alt = sample.altitudeM, alt.isFinite, let startAlt = cooldownStartAltitudeM {
                cooldownAltitudeDeltaM = alt - startAlt
            }
        } else {
            previousYawRad = sample.yawRad
            if let alt = sample.altitudeM, alt.isFinite {
                baselineAltitudeM = alt
            }
        }

        let remaining = cooldownRemaining(at: sample.timestamp)
        if remaining <= 0 {
            if motionDuringCooldown {
                state = .moving
                yawDeltaDeg = cooldownYawDeltaDeg
                motionStartAltitudeM = cooldownStartAltitudeM
                altitudeDeltaM = cooldownAltitudeDeltaM
                motionStartTime = sample.timestamp
                stationaryStartTime = isAboveThreshold ? nil : sample.timestamp
                settledTime = nil
                motionDuringCooldown = false
                cooldownYawDeltaDeg = 0.0
                cooldownStartAltitudeM = nil
                cooldownAltitudeDeltaM = nil
                previousYawRad = sample.yawRad
                return MotionUpdate(
                    state: .moving,
                    shouldTrigger: false,
                    yawDeltaDeg: yawDeltaDeg,
                    pitchDeg: pitchDeg,
                    altitudeDeltaM: altitudeDeltaM,
                    linearAccelG: accelMag,
                    gyroRadPerSec: gyroMag,
                    motionDuration: 0,
                    stationaryDuration: 0,
                    cooldownRemaining: 0
                )
            }

            resetForIdle(keepingYaw: sample.yawRad, altitudeM: sample.altitudeM, timestamp: sample.timestamp)
            return MotionUpdate(
                state: .idle,
                shouldTrigger: false,
                yawDeltaDeg: 0.0,
                pitchDeg: pitchDeg,
                altitudeDeltaM: nil,
                linearAccelG: accelMag,
                gyroRadPerSec: gyroMag,
                motionDuration: 0,
                stationaryDuration: 0,
                cooldownRemaining: 0
            )
        }

        return MotionUpdate(
            state: .cooldown,
            shouldTrigger: false,
            yawDeltaDeg: motionDuringCooldown ? cooldownYawDeltaDeg : yawDeltaDeg,
            pitchDeg: pitchDeg,
            altitudeDeltaM: motionDuringCooldown ? cooldownAltitudeDeltaM : altitudeDeltaM,
            linearAccelG: accelMag,
            gyroRadPerSec: gyroMag,
            motionDuration: 0,
            stationaryDuration: 0,
            cooldownRemaining: remaining
        )
    }

    private mutating func resetForIdle(keepingYaw yawRad: Double, altitudeM: Double?, timestamp: TimeInterval) {
        state = .idle
        yawDeltaDeg = 0.0
        altitudeDeltaM = nil
        motionDuringCooldown = false
        motionStartTime = nil
        stationaryStartTime = nil
        settledTime = nil
        motionStartAltitudeM = nil
        cooldownYawDeltaDeg = 0.0
        cooldownStartAltitudeM = nil
        cooldownAltitudeDeltaM = nil
        if let alt = altitudeM, alt.isFinite {
            baselineAltitudeM = alt
        }
        previousYawRad = yawRad
        lastTimestamp = timestamp
    }

    private mutating func updateAltitudeDelta(current: Double?) {
        guard let current, current.isFinite, let start = motionStartAltitudeM else { return }
        altitudeDeltaM = current - start
    }

    private mutating func accumulateYaw(to currentYawRad: Double) {
        guard let previousYawRad else {
            self.previousYawRad = currentYawRad
            return
        }
        let deltaRad = Self.wrappedAngleDeltaRadians(from: previousYawRad, to: currentYawRad)
        yawDeltaDeg += deltaRad * (180.0 / .pi)
        self.previousYawRad = currentYawRad
    }

    private func cooldownRemaining(at timestamp: TimeInterval) -> TimeInterval {
        guard let settledTime else { return 0 }
        let elapsed = timestamp - settledTime
        return max(0, config.cooldownDuration - elapsed)
    }

    /// Computes shortest signed angular delta in `[-pi, pi]` to avoid ±360° jumps at the ±pi boundary.
    public static func wrappedAngleDeltaRadians(from previous: Double, to current: Double) -> Double {
        var delta = current - previous
        while delta > .pi {
            delta -= 2.0 * .pi
        }
        while delta < -.pi {
            delta += 2.0 * .pi
        }
        return delta
    }
}
