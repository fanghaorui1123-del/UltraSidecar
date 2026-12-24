import Foundation
import CoreGraphics
import AppKit

public struct DisplaySnapshot: Sendable {
    public let id: CGDirectDisplayID
    public let bounds: CGRect
    public let isBuiltIn: Bool
    public let name: String
}

public enum ArrangeOutcome: String, Sendable {
    case moved
    case alreadyAligned
    case notFound
    case uncertain
    case failed
}

/// Automatically positions the Sidecar (iPad) display relative to the Mac's primary/built-in display
/// using CoreGraphics `CGConfigureDisplayOrigin`.
public final class SidecarArranger: @unchecked Sendable {
    private let lock = NSLock()
    private var previousLayout: (displayID: CGDirectDisplayID, origin: CGPoint)?

    public init() {}

    public var canRestorePreviousLayout: Bool {
        lock.lock()
        defer { lock.unlock() }
        return previousLayout != nil
    }

    /// Pure geometry helper (unit-testable without live Sidecar hardware).
    /// Computes the target origin `(x, y)` for `sidecarBounds` relative to `primaryBounds`.
    /// Bottom-aligned for left/right placement; horizontally centered for top/bottom/center placement.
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
        case .top:
            // Place flush above primary screen, horizontally centered
            return CGPoint(x: px + (pw - sw) / 2, y: py - sh)
        case .bottom, .center:
            // Place flush below primary screen, horizontally centered
            return CGPoint(x: px + (pw - sw) / 2, y: py + ph)
        case .uncertain:
            return nil
        }
    }

    private func screenNamesByDisplayID() -> [CGDirectDisplayID: String] {
        let fetch: @Sendable () -> [CGDirectDisplayID: String] = {
            MainActor.assumeIsolated {
                Dictionary(
                    uniqueKeysWithValues: NSScreen.screens.compactMap { screen in
                        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                            return nil
                        }
                        return (CGDirectDisplayID(num.uint32Value), screen.localizedName)
                    }
                )
            }
        }
        if Thread.isMainThread {
            return fetch()
        } else {
            return DispatchQueue.main.sync(execute: fetch)
        }
    }

    public func listDisplays() -> [DisplaySnapshot] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }

        let nameByID = screenNamesByDisplayID()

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
    /// Deliberately does NOT fall back to arbitrary 2-display setups so regular HDMI/USB-C monitors
    /// are never accidentally rearranged.
    public func findSidecarDisplay() -> DisplaySnapshot? {
        let displays = listDisplays()
        return displays.first(where: {
            !$0.isBuiltIn && ($0.name.localizedCaseInsensitiveContains("Sidecar") || $0.name.localizedCaseInsensitiveContains("iPad"))
        })
    }

    /// Moves the Sidecar display to `position` relative to the built-in Mac display.
    /// Returns a precise outcome distinguishing `.moved`, `.alreadyAligned`, `.notFound`, `.uncertain`, and `.failed`.
    @discardableResult
    public func arrangeSidecar(to position: RelativePosition) -> ArrangeOutcome {
        guard position != .uncertain else { return .uncertain }
        let displays = listDisplays()
        guard let primary = displays.first(where: { $0.isBuiltIn }) ?? displays.first,
              let sidecar = displays.first(where: {
                  !$0.isBuiltIn && ($0.name.localizedCaseInsensitiveContains("Sidecar") || $0.name.localizedCaseInsensitiveContains("iPad"))
              }),
              sidecar.id != primary.id,
              let origin = Self.targetOrigin(for: position, primaryBounds: primary.bounds, sidecarBounds: sidecar.bounds) else {
            return .notFound
        }

        // Skip if already within 4pt of target origin
        if abs(sidecar.bounds.origin.x - origin.x) <= 4 && abs(sidecar.bounds.origin.y - origin.y) <= 4 {
            return .alreadyAligned
        }

        let oldOrigin = sidecar.bounds.origin
        guard applyDisplayOrigin(displayID: sidecar.id, origin: origin) else {
            return .failed
        }

        lock.lock()
        previousLayout = (displayID: sidecar.id, origin: oldOrigin)
        lock.unlock()
        return .moved
    }

    /// Restores the Sidecar display to its origin immediately before the last successful move.
    @discardableResult
    public func restorePreviousLayout() -> ArrangeOutcome {
        lock.lock()
        let saved = previousLayout
        lock.unlock()
        guard let saved else { return .notFound }

        let displays = listDisplays()
        guard let current = displays.first(where: { $0.id == saved.displayID }),
              !current.isBuiltIn else {
            lock.lock()
            previousLayout = nil
            lock.unlock()
            return .notFound
        }

        if abs(current.bounds.origin.x - saved.origin.x) <= 4 && abs(current.bounds.origin.y - saved.origin.y) <= 4 {
            lock.lock()
            previousLayout = nil
            lock.unlock()
            return .alreadyAligned
        }

        guard applyDisplayOrigin(displayID: saved.displayID, origin: saved.origin) else {
            return .failed
        }

        lock.lock()
        previousLayout = nil
        lock.unlock()
        return .moved
    }

    private func applyDisplayOrigin(displayID: CGDirectDisplayID, origin: CGPoint) -> Bool {
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let cfg = configRef else {
            return false
        }

        let err = CGConfigureDisplayOrigin(cfg, displayID, Int32(origin.x.rounded()), Int32(origin.y.rounded()))
        guard err == .success else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
    }
}
