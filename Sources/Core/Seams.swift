import CoreGraphics
import Darwin
import Foundation

// Seams.swift — inter-module seams (frozen by the coordinator).
// ⚠️ Public signatures in this file are contracts between parallel tickets:
//   - SpaceProviding / SpaceEntry: consumed by SnapshotEngine (ticket 12), implemented by SpaceAdapter (ticket 13).
//   - Displays: public-API display enumeration/geometry/stable UUID (spec §5.1, ported from the validated spike 05).
// Signature changes cause parallel-ticket merge conflicts; do not change them unless the coordinator requests it. Internal bug fixes are allowed.

/// Managed Space description (snapshot schema references Spaces by displayUUID + index, spec §7.3).
public struct SpaceEntry: Equatable, Sendable {
    /// SLS space id64 (== ManagedSpaceID, measured equal in spec §5.1).
    public let spaceID: Int64
    /// Stable UUID of the owning display.
    public let displayUUID: String
    /// One-based order per display (referenced by snapshot schema spaceIndex).
    public let index: Int
    /// 0 = user desktop, 4 = fullscreen (measured in spec §5.1).
    public let kind: Int

    public init(spaceID: Int64, displayUUID: String, index: Int, kind: Int) {
        self.spaceID = spaceID
        self.displayUUID = displayUUID
        self.index = index
        self.kind = kind
    }
}

/// Space source seam: SnapshotEngine maps windows to spaceIndex; SpaceAdapter supplies the SLS implementation.
public protocol SpaceProviding: Sendable {
    /// All managed Spaces (including each display's fullscreen Spaces), equivalent to flattened SLSCopyManagedDisplaySpaces.
    func managedSpaces() throws -> [SpaceEntry]

    /// CGWindowID (kCGWindowNumber) → spaceID; minimized windows report their original Space (measured in spec §5.1).
    func spaceIDsByWindowID() throws -> [UInt32: Int64]

    /// Ordered-out windows from the supplied set (SLSWindowIsOrderedIn == false: hidden auxiliary and minimized windows,
    /// acceptance4 R1 diagnosis); nil = ordering data unavailable. Added in display-presets ticket 11 (default implementation preserves existing conformers).
    func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>?
}

public extension SpaceProviding {
    /// Default: ordering data unavailable (Core.LiveWindowSet degrades without excluding by ordering).
    func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>? { nil }
}

/// SpaceEntry.kind semantic values and human-readable names (measured spec §5.1: 0=user desktop, 4=fullscreen).
/// Consumers: DebugCLI (list-spaces/move-window output), RestoreEngine (fullscreen Space detection).
public enum SpaceKind {
    /// User desktop.
    public static let user = 0
    /// Space dedicated to a fullscreen app.
    public static let fullscreen = 4

    /// kind → human-readable name (debug output; unknown values fall back to ?kind=<n>).
    public static func kindName(_ kind: Int) -> String {
        switch kind {
        case user: return "user"
        case fullscreen: return "fullscreen"
        default: return "?kind=\(kind)"
        }
    }
}

/// Public API: display enumeration, geometry, rotation, and stable UUID.
/// UUID uses CGDisplayCreateUUIDFromDisplayID (dlsym, see spike; partially private capability in spec §5.1, measured stable).
public enum Displays: Sendable {
    public struct Info: Equatable, Sendable {
        public let id: CGDirectDisplayID
        public let bounds: CGRect
        public let uuid: String?

        /// Public initializer: needed for injection outside Displays.active() (simulate-restore dry runs, test stubs).
        /// Additive only; existing signatures unchanged (Seams.swift's frozen contract is preserved).
        public init(id: CGDirectDisplayID, bounds: CGRect, uuid: String?) {
            self.id = id
            self.bounds = bounds
            self.uuid = uuid
        }
    }

    private typealias DisplayUUIDFn = @convention(c) (UInt32) -> CFUUID?

    private static let uuidFn: DisplayUUIDFn? = {
        let libs = [
            "/System/Library/Frameworks/ColorSync.framework/ColorSync",
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            "",
        ]
        for lib in libs {
            let h = lib.isEmpty ? dlopen(nil, RTLD_LAZY) : dlopen(lib, RTLD_LAZY)
            guard let hh = h, let p = dlsym(hh, "CGDisplayCreateUUIDFromDisplayID") else { continue }
            return unsafeBitCast(p, to: DisplayUUIDFn.self)
        }
        return nil
    }()

    /// All active displays sorted left to right by origin.x, then origin.y (same as spike displays()).
    public static func active() -> [Info] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return (0..<Int(count)).map { i -> Info in
            let id = ids[i]
            return Info(id: id, bounds: CGDisplayBounds(id), uuid: uuid(for: id))
        }
        .sorted { ($0.bounds.minX, $0.bounds.minY) < ($1.bounds.minX, $1.bounds.minY) }
    }

    /// Stable display UUID (same as SLS Display Identifier, spec §5.1).
    public static func uuid(for id: CGDirectDisplayID) -> String? {
        guard let f = uuidFn, let cfuuid = f(id) else { return nil }
        return CFUUIDCreateString(nil, cfuuid) as String?
    }

    /// Owning display's full CGDisplayBounds (not visible frame; normalization basis for proportional coordinates, spec §7.2).
    public static func bounds(for id: CGDirectDisplayID) -> CGRect {
        CGDisplayBounds(id)
    }

    /// Capture rotation angle (0/90/180/270, spec §7.2).
    public static func rotation(for id: CGDirectDisplayID) -> Int {
        Int(CGDisplayRotation(id))
    }
}
