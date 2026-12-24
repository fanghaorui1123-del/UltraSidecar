import Foundation
import UltraSidecarCore

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: UltraSidecarCLI <device-info|emit|analyze> [options]\n", stderr)
    exit(1)
}

let emitter = BuiltInAudioEmitter()
let analyzer = TDOAAnalyzer()
let arranger = SidecarArranger()

switch args[1] {
case "device-info":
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
    var targetVolume: Float = 0.85
    var preferBuiltIn = true

    var i = 2
    while i < args.count {
        switch args[i] {
        case "--gain":
            if i + 1 < args.count, let v = Float(args[i + 1]) { gain = v }
            i += 2
        case "--boost-volume":
            if i + 1 < args.count { boostVolume = (args[i + 1] != "0" && args[i + 1].lowercased() != "false") }
            i += 2
        case "--target-volume":
            if i + 1 < args.count, let v = Float(args[i + 1]) { targetVolume = v }
            i += 2
        case "--default-device":
            preferBuiltIn = false
            i += 1
        default:
            i += 1
        }
    }

    do {
        let dev = try emitter.emit(
            gain: gain,
            preferBuiltIn: preferBuiltIn,
            boostVolume: boostVolume,
            targetVolume: targetVolume
        )
        struct EmitResp: Codable {
            let ok: Bool
            let device: String
            let isBuiltIn: Bool
            let boostVolume: Bool
            let targetVolume: Float
        }
        printJSON(EmitResp(
            ok: true,
            device: dev.name,
            isBuiltIn: dev.isBuiltIn,
            boostVolume: boostVolume,
            targetVolume: targetVolume
        ))
    } catch {
        fputs("Emit error: \(error.localizedDescription)\n", stderr)
        exit(2)
    }

case "analyze":
    guard args.count >= 3 else {
        fputs("Usage: UltraSidecarCLI analyze <f32_pcm_path> [--sample-rate 48000] [--auto-arrange 1] [--yaw-delta deg] [--pitch-deg deg] [--altitude-delta m]\n", stderr)
        exit(1)
    }
    let path = args[2]
    var sr = 48_000.0
    var autoArrange = true
    var yawDeltaDeg: Double? = nil
    var pitchDeg: Double? = nil
    var altitudeDeltaM: Double? = nil

    var i = 3
    while i < args.count {
        switch args[i] {
        case "--sample-rate":
            if i + 1 < args.count, let v = Double(args[i + 1]) { sr = v }
            i += 2
        case "--auto-arrange":
            if i + 1 < args.count { autoArrange = (args[i + 1] != "0" && args[i + 1].lowercased() != "false") }
            i += 2
        case "--yaw-delta":
            if i + 1 < args.count, let v = Double(args[i + 1]) { yawDeltaDeg = v }
            i += 2
        case "--pitch-deg":
            if i + 1 < args.count, let v = Double(args[i + 1]) { pitchDeg = v }
            i += 2
        case "--altitude-delta":
            if i + 1 < args.count, let v = Double(args[i + 1]) { altitudeDeltaM = v }
            i += 2
        default:
            i += 1
        }
    }

    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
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
        var sidecarMoved = false
        if autoArrange && res.position != .uncertain && res.validPairs >= 2 && res.confidence >= 0.55 {
            sidecarMoved = arranger.arrangeSidecar(to: res.position)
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
            sidecarMoved: sidecarMoved,
            sidecarName: sidecarName
        ))
    } catch {
        fputs("Analyze error: \(error.localizedDescription)\n", stderr)
        exit(2)
    }

default:
    fputs("Unknown subcommand: \(args[1])\n", stderr)
    exit(1)
}
