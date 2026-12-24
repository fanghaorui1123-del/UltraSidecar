import Foundation
import UltraSidecarCore

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    fputs("\(message)\n", stderr)
    exit(code)
}

func printUsage() {
    fputs("""
    Usage:
      UltraSidecarCLI device-info
      UltraSidecarCLI emit [--gain 0.55] [--boost-volume 1|0] [--allow-unmute 1|0] [--target-volume 0.85] [--default-device]
      UltraSidecarCLI analyze <f32_pcm_path> [--sample-rate 48000] [--auto-arrange 0|1] [--yaw-delta deg] [--pitch-deg deg] [--altitude-delta m]
    \n
    """, stderr)
}

func parseBoolFlag(_ raw: String, name: String) -> Bool {
    switch raw.lowercased() {
    case "1", "true", "yes", "on": return true
    case "0", "false", "no", "off": return false
    default: fail("Invalid boolean value for \(name): \(raw)")
    }
}

func parseFiniteDouble(_ raw: String, name: String, range: ClosedRange<Double>) -> Double {
    guard let v = Double(raw), v.isFinite, range.contains(v) else {
        fail("Invalid value for \(name): \(raw) (expected finite number in \(range.lowerBound)...\(range.upperBound))")
    }
    return v
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    printUsage()
    exit(1)
}

if args[1] == "--help" || args[1] == "-h" {
    printUsage()
    exit(0)
}

let emitter = BuiltInAudioEmitter()
let analyzer = TDOAAnalyzer()
let arranger = SidecarArranger()

switch args[1] {
case "device-info":
    guard args.count == 2 else {
        fail("Unexpected arguments for device-info")
    }
    struct DeviceInfoResp: Codable {
        let builtInName: String?
        let defaultName: String?
        let sidecarName: String?
        let mode: String
    }
    let sidecar = arranger.findSidecarDisplay()
    printJSON(DeviceInfoResp(
        builtInName: emitter.findBuiltInSpeaker()?.name,
        defaultName: emitter.findDefaultOutput()?.name,
        sidecarName: sidecar?.name,
        mode: "TDM 17.8-19.3 kHz"
    ))

case "emit":
    var gain: Float = 0.55
    var boostVolume = true
    var allowUnmute = true
    var targetVolume: Float = 0.85
    var preferBuiltIn = true

    var i = 2
    while i < args.count {
        switch args[i] {
        case "--gain":
            guard i + 1 < args.count else { fail("Missing value for --gain") }
            gain = Float(parseFiniteDouble(args[i + 1], name: "--gain", range: 0.05...1.0))
            i += 2
        case "--boost-volume":
            guard i + 1 < args.count else { fail("Missing value for --boost-volume") }
            boostVolume = parseBoolFlag(args[i + 1], name: "--boost-volume")
            i += 2
        case "--allow-unmute":
            guard i + 1 < args.count else { fail("Missing value for --allow-unmute") }
            allowUnmute = parseBoolFlag(args[i + 1], name: "--allow-unmute")
            i += 2
        case "--target-volume":
            guard i + 1 < args.count else { fail("Missing value for --target-volume") }
            targetVolume = Float(parseFiniteDouble(args[i + 1], name: "--target-volume", range: 0.05...1.0))
            i += 2
        case "--default-device":
            preferBuiltIn = false
            i += 1
        default:
            fail("Unknown option for emit: \(args[i])")
        }
    }

    do {
        let dev = try emitter.emit(
            gain: gain,
            preferBuiltIn: preferBuiltIn,
            boostVolume: boostVolume,
            targetVolume: targetVolume,
            allowUnmute: allowUnmute
        )
        struct EmitResp: Codable {
            let ok: Bool
            let device: String
            let isBuiltIn: Bool
            let boostVolume: Bool
            let allowUnmute: Bool
            let targetVolume: Float
        }
        printJSON(EmitResp(
            ok: true,
            device: dev.name,
            isBuiltIn: dev.isBuiltIn,
            boostVolume: boostVolume,
            allowUnmute: allowUnmute,
            targetVolume: targetVolume
        ))
    } catch {
        fail("Emit error: \(error.localizedDescription)", code: 2)
    }

case "analyze":
    guard args.count >= 3 else {
        fail("Usage: UltraSidecarCLI analyze <f32_pcm_path> [--sample-rate 48000] [--auto-arrange 0|1] [--yaw-delta deg] [--pitch-deg deg] [--altitude-delta m]")
    }
    let path = args[2]
    var sr = 48_000.0
    var autoArrange = false
    var yawDeltaDeg: Double? = nil
    var pitchDeg: Double? = nil
    var altitudeDeltaM: Double? = nil

    var i = 3
    while i < args.count {
        switch args[i] {
        case "--sample-rate":
            guard i + 1 < args.count else { fail("Missing value for --sample-rate") }
            sr = parseFiniteDouble(args[i + 1], name: "--sample-rate", range: 40_000...96_000)
            i += 2
        case "--auto-arrange":
            guard i + 1 < args.count else { fail("Missing value for --auto-arrange") }
            autoArrange = parseBoolFlag(args[i + 1], name: "--auto-arrange")
            i += 2
        case "--yaw-delta":
            guard i + 1 < args.count else { fail("Missing value for --yaw-delta") }
            yawDeltaDeg = parseFiniteDouble(args[i + 1], name: "--yaw-delta", range: -3600...3600)
            i += 2
        case "--pitch-deg":
            guard i + 1 < args.count else { fail("Missing value for --pitch-deg") }
            pitchDeg = parseFiniteDouble(args[i + 1], name: "--pitch-deg", range: -95...95)
            i += 2
        case "--altitude-delta":
            guard i + 1 < args.count else { fail("Missing value for --altitude-delta") }
            altitudeDeltaM = parseFiniteDouble(args[i + 1], name: "--altitude-delta", range: -10...10)
            i += 2
        default:
            fail("Unknown option for analyze: \(args[i])")
        }
    }

    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard data.count >= 4, data.count <= WireProtocol.maxPayloadBytes, data.count % MemoryLayout<Float>.size == 0 else {
            fail("Invalid PCM file size: \(data.count) bytes (expected 4...\(WireProtocol.maxPayloadBytes), multiple of 4)", code: 2)
        }
        let count = data.count / MemoryLayout<Float>.size
        var samples = [Float](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0, count: count * MemoryLayout<Float>.size) }

        let res = analyzer.analyze(
            signal: samples,
            sampleRate: sr,
            yawDeltaDeg: yawDeltaDeg,
            pitchDeg: pitchDeg,
            altitudeDeltaM: altitudeDeltaM
        )
        let outcome: ArrangeOutcome
        if autoArrange && res.position != .uncertain && res.validPairs >= 2 && res.confidence >= 0.55 {
            outcome = arranger.arrangeSidecar(to: res.position)
        } else {
            outcome = res.position == .uncertain ? .uncertain : .notFound
        }
        let sidecarName = arranger.findSidecarDisplay()?.name

        struct AnalyzeResp: Codable {
            let position: String
            let verticalPosition: String?
            let verticalSource: String?
            let pitchDeg: Double?
            let altitudeDeltaM: Double?
            let confidence: Double
            let deltaSamples: Double
            let deltaMs: Double
            let pathDiffCm: Double
            let snrLeft: Double
            let snrRight: Double
            let validPulses: Int
            let sampleRate: Double
            let sidecarMoved: Bool
            let arrangeStatus: String
            let sidecarName: String?
        }

        printJSON(AnalyzeResp(
            position: res.position.rawValue,
            verticalPosition: res.verticalPosition?.rawValue,
            verticalSource: res.verticalSource,
            pitchDeg: res.pitchDeg,
            altitudeDeltaM: res.altitudeDeltaM,
            confidence: res.confidence,
            deltaSamples: res.deltaSamples,
            deltaMs: res.deltaMs,
            pathDiffCm: res.pathDiffCm,
            snrLeft: res.snrLeft,
            snrRight: res.snrRight,
            validPulses: res.validPairs,
            sampleRate: res.sampleRate,
            sidecarMoved: outcome == .moved,
            arrangeStatus: outcome.rawValue,
            sidecarName: sidecarName
        ))
    } catch {
        fail("Analyze error: \(error.localizedDescription)", code: 2)
    }

default:
    printUsage()
    fail("Unknown subcommand: \(args[1])")
}
