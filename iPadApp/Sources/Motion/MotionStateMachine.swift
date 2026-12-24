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

    public init(
        timestamp: TimeInterval,
        userAccelX: Double,
        userAccelY: Double,
        userAccelZ: Double,
        gyroX: Double,
        gyroY: Double,
        gyroZ: Double,
        yawRad: Double
    ) {
        self.timestamp = timestamp
        self.userAccelX = userAccelX
        self.userAccelY = userAccelY
        self.userAccelZ = userAccelZ
        self.gyroX = gyroX
        self.gyroY = gyroY
        self.gyroZ = gyroZ
        self.yawRad = yawRad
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
    public let config: MotionConfig

    public private(set) var state: MotionState = .idle
    public private(set) var yawDeltaDeg: Double = 0.0

    private var motionStartTime: TimeInterval?
    private var stationaryStartTime: TimeInterval?
    private var settledTime: TimeInterval?
    private var previousYawRad: Double?
    private var lastTimestamp: TimeInterval?

    public init(config: MotionConfig = MotionConfig()) {
        self.config = config
    }

    public mutating func reset() {
        state = .idle
        yawDeltaDeg = 0.0
        motionStartTime = nil
        stationaryStartTime = nil
        settledTime = nil
        previousYawRad = nil
        lastTimestamp = nil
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
                linearAccelG: accelMag,
                gyroRadPerSec: gyroMag,
                motionDuration: 0,
                stationaryDuration: 0,
                cooldownRemaining: cooldownRemaining(at: lastTimestamp)
            )
        }
        lastTimestamp = sample.timestamp

        switch state {
        case .idle:
            if isAboveThreshold {
                if motionStartTime == nil {
                    motionStartTime = sample.timestamp
                    if let previousYawRad {
                        yawDeltaDeg = Self.wrappedAngleDeltaRadians(from: previousYawRad, to: sample.yawRad) * (180.0 / .pi)
                    } else {
                        yawDeltaDeg = 0.0
                    }
                    previousYawRad = sample.yawRad
                } else {
                    accumulateYaw(to: sample.yawRad)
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
                    linearAccelG: accelMag,
                    gyroRadPerSec: gyroMag,
                    motionDuration: motionDuration,
                    stationaryDuration: 0,
                    cooldownRemaining: 0
                )
            } else {
                motionStartTime = nil
                previousYawRad = sample.yawRad
                yawDeltaDeg = 0.0
                return MotionUpdate(
                    state: .idle,
                    shouldTrigger: false,
                    yawDeltaDeg: 0.0,
                    linearAccelG: accelMag,
                    gyroRadPerSec: gyroMag,
                    motionDuration: 0,
                    stationaryDuration: 0,
                    cooldownRemaining: 0
                )
            }

        case .moving:
            accumulateYaw(to: sample.yawRad)
            let motionDuration = sample.timestamp - (motionStartTime ?? sample.timestamp)

            if isAboveThreshold {
                stationaryStartTime = nil
                return MotionUpdate(
                    state: .moving,
                    shouldTrigger: false,
                    yawDeltaDeg: yawDeltaDeg,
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
                    let finalYawDelta = yawDeltaDeg
                    return MotionUpdate(
                        state: .settled,
                        shouldTrigger: true,
                        yawDeltaDeg: finalYawDelta,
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
            let remaining = cooldownRemaining(at: sample.timestamp)
            if remaining <= 0 {
                resetForIdle(keepingYaw: sample.yawRad, timestamp: sample.timestamp)
                return MotionUpdate(
                    state: .idle,
                    shouldTrigger: false,
                    yawDeltaDeg: 0.0,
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
                yawDeltaDeg: yawDeltaDeg,
                linearAccelG: accelMag,
                gyroRadPerSec: gyroMag,
                motionDuration: 0,
                stationaryDuration: 0,
                cooldownRemaining: remaining
            )

        case .cooldown:
            let remaining = cooldownRemaining(at: sample.timestamp)
            if remaining <= 0 {
                resetForIdle(keepingYaw: sample.yawRad, timestamp: sample.timestamp)
                return MotionUpdate(
                    state: .idle,
                    shouldTrigger: false,
                    yawDeltaDeg: 0.0,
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
                yawDeltaDeg: yawDeltaDeg,
                linearAccelG: accelMag,
                gyroRadPerSec: gyroMag,
                motionDuration: 0,
                stationaryDuration: 0,
                cooldownRemaining: remaining
            )
        }
    }

    private mutating func resetForIdle(keepingYaw yawRad: Double, timestamp: TimeInterval) {
        state = .idle
        yawDeltaDeg = 0.0
        motionStartTime = nil
        stationaryStartTime = nil
        settledTime = nil
        previousYawRad = yawRad
        lastTimestamp = timestamp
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
