import Combine
import Foundation

#if canImport(CoreMotion) && !os(macOS)
import CoreMotion
#endif

/// Snapshot of relative orientation and elevation change captured when a move settles.
public struct MotionSettledContext: Sendable, Equatable {
    public let yawDeltaDeg: Double
    public let pitchDeg: Double?
    public let altitudeDeltaM: Double?

    public init(yawDeltaDeg: Double, pitchDeg: Double?, altitudeDeltaM: Double?) {
        self.yawDeltaDeg = yawDeltaDeg
        self.pitchDeg = pitchDeg
        self.altitudeDeltaM = altitudeDeltaM
    }
}

/// CoreMotion wrapper around the pure `MotionStateMachine`.
///
/// Uses `xArbitraryZVertical` (pure gyro + accelerometer, no magnetometer) at 25 Hz
/// so magnetic interference from MacBook speakers/laptop magnets never corrupts yaw delta.
/// Also computes orientation-independent screen tilt (`pitchDeg` from gravity Z) and
/// optionally tracks relative elevation change (`CMAltimeter`) to distinguish above vs below Mac.
@MainActor
public final class MotionTrigger: ObservableObject {
    public static let defaultSampleRateHz: Double = 25.0
    /// Minimum interval between routine `@Published` UI telemetry updates (~8-10 Hz at 25 Hz IMU input).
    /// State transitions and trigger events always publish immediately.
    public static let telemetryPublishInterval: TimeInterval = 0.10

    @Published public private(set) var isRunning = false
    @Published public private(set) var state: MotionState = .idle
    @Published public private(set) var yawDeltaDeg: Double = 0.0
    @Published public private(set) var pitchDeg: Double?
    @Published public private(set) var altitudeDeltaM: Double?
    @Published public private(set) var linearAccelG: Double = 0.0
    @Published public private(set) var gyroRadPerSec: Double = 0.0
    @Published public private(set) var cooldownRemaining: TimeInterval = 0.0
    @Published public private(set) var isHardwareAvailable = false
    @Published public private(set) var isBarometerAvailable = false
    @Published public private(set) var statusMessage: String?

    /// Invoked on the main actor when the device finishes moving and settles for `settleDuration`.
    public var onSettledTrigger: ((Double) -> Void)?
    /// Extended callback including screen tilt (`pitchDeg`) and barometer delta (`altitudeDeltaM`).
    public var onSettledContext: ((MotionSettledContext) -> Void)?

    private var machine: MotionStateMachine
    private var latestAltitudeM: Double?
    private var lastTelemetryPublishTimestamp: TimeInterval?

    #if canImport(CoreMotion) && !os(macOS)
    private let motionManager = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.ultrasidecar.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()
    #endif

    public init(config: MotionConfig = MotionConfig()) {
        self.machine = MotionStateMachine(config: config)
        #if canImport(CoreMotion) && !os(macOS)
        self.isHardwareAvailable = motionManager.isDeviceMotionAvailable
        self.isBarometerAvailable = CMAltimeter.isRelativeAltitudeAvailable()
        #else
        self.isHardwareAvailable = false
        self.isBarometerAvailable = false
        #endif
    }

    public func start() {
        guard !isRunning else { return }
        machine.reset()
        latestAltitudeM = nil
        applyResetPublishedState()

        #if canImport(CoreMotion) && !os(macOS)
        guard motionManager.isDeviceMotionAvailable else {
            isHardwareAvailable = false
            statusMessage = "当前设备不支持 DeviceMotion"
            return
        }

        isHardwareAvailable = true
        statusMessage = nil

        if CMAltimeter.isRelativeAltitudeAvailable() {
            isBarometerAvailable = true
            altimeter.startRelativeAltitudeUpdates(to: queue) { [weak self] data, _ in
                guard let altitude = data?.relativeAltitude.doubleValue, altitude.isFinite else { return }
                Task { @MainActor [weak self] in
                    self?.latestAltitudeM = altitude
                }
            }
        } else {
            isBarometerAvailable = false
        }

        motionManager.deviceMotionUpdateInterval = 1.0 / Self.defaultSampleRateHz
        motionManager.startDeviceMotionUpdates(
            using: .xArbitraryZVertical,
            to: queue
        ) { [weak self] motion, error in
            if let error {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.statusMessage = "IMU 错误：\(message)"
                }
                return
            }
            guard let motion else { return }

            let gx = motion.gravity.x
            let gy = motion.gravity.y
            let gz = motion.gravity.z
            let pitch = Self.screenTiltDegrees(gravityX: gx, gravityY: gy, gravityZ: gz)

            let timestamp = motion.timestamp
            let ax = motion.userAcceleration.x
            let ay = motion.userAcceleration.y
            let az = motion.userAcceleration.z
            let rx = motion.rotationRate.x
            let ry = motion.rotationRate.y
            let rz = motion.rotationRate.z
            let yaw = motion.attitude.yaw

            Task { @MainActor [weak self] in
                guard let self else { return }
                let sample = IMUSample(
                    timestamp: timestamp,
                    userAccelX: ax,
                    userAccelY: ay,
                    userAccelZ: az,
                    gyroX: rx,
                    gyroY: ry,
                    gyroZ: rz,
                    yawRad: yaw,
                    pitchDeg: pitch,
                    altitudeM: self.latestAltitudeM
                )
                self.handle(sample)
            }
        }
        isRunning = true
        #else
        statusMessage = "IMU 硬件仅在 iPadOS / iOS 真机可用"
        #endif
    }

    public func stop() {
        #if canImport(CoreMotion) && !os(macOS)
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.stopRelativeAltitudeUpdates()
        }
        #endif
        isRunning = false
        latestAltitudeM = nil
        machine.reset()
        applyResetPublishedState()
    }

    public func resetStateMachine() {
        machine.reset()
        applyResetPublishedState()
    }

    /// Orientation-independent screen tilt from vertical using CoreMotion gravity vector.
    /// - `0°`: upright vertical screen
    /// - `+90°`: lying flat face-up on desk (typical below Mac)
    /// - negative: tilted forward facing slightly down (typical elevated stand above Mac)
    nonisolated public static func screenTiltDegrees(gravityX: Double, gravityY: Double, gravityZ: Double) -> Double {
        let gMag = (gravityX * gravityX + gravityY * gravityY + gravityZ * gravityZ).squareRoot()
        guard gMag > 1e-6 else { return 0.0 }
        let clamped = max(-1.0, min(1.0, -gravityZ / gMag))
        return asin(clamped) * (180.0 / .pi)
    }

    /// Exposed so tests or simulators can inject synthetic IMU samples if desired.
    public func handle(_ sample: IMUSample) {
        let update = machine.process(sample)
        let stateChanged = (update.state != state)
        let shouldPublishTelemetry: Bool
        if let lastPublish = lastTelemetryPublishTimestamp {
            shouldPublishTelemetry =
                sample.timestamp < lastPublish ||
                (sample.timestamp - lastPublish) >= Self.telemetryPublishInterval
        } else {
            shouldPublishTelemetry = true
        }

        if stateChanged {
            state = update.state
        }

        if stateChanged || update.shouldTrigger || shouldPublishTelemetry {
            lastTelemetryPublishTimestamp = sample.timestamp
            yawDeltaDeg = update.yawDeltaDeg
            pitchDeg = update.pitchDeg
            altitudeDeltaM = update.altitudeDeltaM
            linearAccelG = update.linearAccelG
            gyroRadPerSec = update.gyroRadPerSec
            cooldownRemaining = update.cooldownRemaining
        }

        if update.shouldTrigger {
            let ctx = MotionSettledContext(
                yawDeltaDeg: update.yawDeltaDeg,
                pitchDeg: update.pitchDeg,
                altitudeDeltaM: update.altitudeDeltaM
            )
            onSettledContext?(ctx)
            onSettledTrigger?(update.yawDeltaDeg)
        }
    }

    private func applyResetPublishedState() {
        lastTelemetryPublishTimestamp = nil
        state = .idle
        yawDeltaDeg = 0.0
        pitchDeg = nil
        altitudeDeltaM = nil
        linearAccelG = 0.0
        gyroRadPerSec = 0.0
        cooldownRemaining = 0.0
    }
}
