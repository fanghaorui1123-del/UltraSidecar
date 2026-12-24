import Foundation
import CoreGraphics
import AppKit

public struct DisplaySnapshot: Sendable {
    public let id: CGDirectDisplayID
    public let bounds: CGRect
    public let isBuiltIn: Bool
    public let name: String
}

/// Automatically positions the Sidecar (iPad) display relative to the Mac's primary/built-in display
/// using CoreGraphics `CGConfigureDisplayOrigin`.
public final class SidecarArranger: @unchecked Sendable {
    public init() {}

    /// Pure geometry helper (unit-testable without live Sidecar hardware).
    /// Computes the target origin `(x, y)` for `sidecarBounds` relative to `primaryBounds`.
    /// Bottom-aligned for left/right placement; horizontally centered for below placement.
    public static func targetOrigin(
        for position: RelativePosition,
        primaryBounds: CGRect,
        sidecarBounds: CGRect
    ) -> CGPoint? {
        let px = Int(primaryBounds.origin.x.rounded())
        let py = Int(primaryBounds.origin.y.rounded())
        let pw = Int(primaryBounds.width.rounded())
        let ph = Int(primaryBounds.height.rounded())
        let sw = Int(sidecarBounds.width.rounded())
        let sh = Int(sidecarBounds.height.rounded())

        switch position {
        case .left:
            // Place flush on the left, bottom-aligned with primary screen
            return CGPoint(x: px - sw, y: py + (ph - sh))
        case .right:
            // Place flush on the right, bottom-aligned with primary screen
            return CGPoint(x: px + pw, y: py + (ph - sh))
        case .center:
            // Place flush below primary screen, horizontally centered
            return CGPoint(x: px + (pw - sw) / 2, y: py + ph)
        case .uncertain:
            return nil
        }
    }

    public func listDisplays() -> [DisplaySnapshot] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }

        let nameByID: [CGDirectDisplayID: String] = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen in
                guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                return (CGDirectDisplayID(num.uint32Value), screen.localizedName)
            }
        )

        return ids.prefix(Int(count)).map { id in
            DisplaySnapshot(
                id: id,
                bounds: CGDisplayBounds(id),
                isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                name: nameByID[id] ?? "Display \(id)"
            )
        }
    }

    /// Finds the Sidecar (iPad) display if currently connected.
    public func findSidecarDisplay() -> DisplaySnapshot? {
        let displays = listDisplays()
        // Prefer display explicitly named Sidecar / iPad
        if let explicit = displays.first(where: { !$0.isBuiltIn && ($0.name.localizedCaseInsensitiveContains("Sidecar") || $0.name.localizedCaseInsensitiveContains("iPad")) }) {
            return explicit
        }
        // Fallback: if there are exactly 2 displays (built-in + 1 external), use the non-built-in display
        if displays.count == 2, let builtIn = displays.first(where: { $0.isBuiltIn }),
           let other = displays.first(where: { $0.id != builtIn.id }) {
            return other
        }
        return nil
    }

    /// Moves the Sidecar display to `position` relative to the built-in Mac display.
    /// Returns `true` if a display configuration was applied.
    @discardableResult
    public func arrangeSidecar(to position: RelativePosition) -> Bool {
        guard position != .uncertain else { return false }
        let displays = listDisplays()
        guard let primary = displays.first(where: { $0.isBuiltIn }) ?? displays.first,
              let sidecar = findSidecarDisplay(),
              sidecar.id != primary.id,
              let origin = Self.targetOrigin(for: position, primaryBounds: primary.bounds, sidecarBounds: sidecar.bounds) else {
            return false
        }

        // Skip if already within 4pt of target origin
        if abs(sidecar.bounds.origin.x - origin.x) <= 4 && abs(sidecar.bounds.origin.y - origin.y) <= 4 {
            return true
        }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let cfg = configRef else {
            return false
        }

        let err = CGConfigureDisplayOrigin(cfg, sidecar.id, Int32(origin.x.rounded()), Int32(origin.y.rounded()))
        guard err == .success else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        return CGCompleteDisplayConfiguration(cfg, .permanently) == .success
    }
}
