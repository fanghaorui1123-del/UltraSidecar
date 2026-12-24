import Combine
import Foundation

#if canImport(CoreMotion) && !os(macOS)
import CoreMotion
#endif

/// CoreMotion wrapper around the pure `MotionStateMachine`.
///
/// Uses `xArbitraryZVertical` (pure gyro + accelerometer, no magnetometer) at 25 Hz
/// so magnetic interference from MacBook speakers/laptop magnets never corrupts yaw delta.
@MainActor
public final class MotionTrigger: ObservableObject {
    public static let defaultSampleRateHz: Double = 25.0

    @Published public private(set) var isRunning = false
    @Published public private(set) var state: MotionState = .idle
    @Published public private(set) var yawDeltaDeg: Double = 0.0
    @Published public private(set) var linearAccelG: Double = 0.0
    @Published public private(set) var gyroRadPerSec: Double = 0.0
    @Published public private(set) var cooldownRemaining: TimeInterval = 0.0
    @Published public private(set) var isHardwareAvailable = false
    @Published public private(set) var statusMessage: String?

    /// Invoked on the main actor when the device finishes moving and settles for `settleDuration`.
    public var onSettledTrigger: ((Double) -> Void)?

    private var machine: MotionStateMachine

    #if canImport(CoreMotion) && !os(macOS)
    private let motionManager = CMMotionManager()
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
        #else
        self.isHardwareAvailable = false
        #endif
    }

    public func start() {
        guard !isRunning else { return }
        machine.reset()
        applyResetPublishedState()

        #if canImport(CoreMotion) && !os(macOS)
        guard motionManager.isDeviceMotionAvailable else {
            isHardwareAvailable = false
            statusMessage = "当前设备不支持 DeviceMotion"
            return
        }

        isHardwareAvailable = true
        statusMessage = nil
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

            let sample = IMUSample(
                timestamp: motion.timestamp,
                userAccelX: motion.userAcceleration.x,
                userAccelY: motion.userAcceleration.y,
                userAccelZ: motion.userAcceleration.z,
                gyroX: motion.rotationRate.x,
                gyroY: motion.rotationRate.y,
                gyroZ: motion.rotationRate.z,
                yawRad: motion.attitude.yaw
            )

            Task { @MainActor [weak self] in
                self?.handle(sample)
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
        #endif
        isRunning = false
        machine.reset()
        applyResetPublishedState()
    }

    public func resetStateMachine() {
        machine.reset()
        applyResetPublishedState()
    }

    /// Exposed so tests or simulators can inject synthetic IMU samples if desired.
    public func handle(_ sample: IMUSample) {
        let update = machine.process(sample)
        state = update.state
        yawDeltaDeg = update.yawDeltaDeg
        linearAccelG = update.linearAccelG
        gyroRadPerSec = update.gyroRadPerSec
        cooldownRemaining = update.cooldownRemaining

        if update.shouldTrigger {
            onSettledTrigger?(update.yawDeltaDeg)
        }
    }

    private func applyResetPublishedState() {
        state = .idle
        yawDeltaDeg = 0.0
        linearAccelG = 0.0
        gyroRadPerSec = 0.0
        cooldownRemaining = 0.0
    }
}
