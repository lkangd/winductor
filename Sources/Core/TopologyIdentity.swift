import CoreGraphics
import CryptoKit
import Foundation

// TopologyIdentity.swift — topology identity (spec §3.1/§3.2/§3.3, ADR 0002). Pure functions, no IO.

/// Topology input: current state of one active display (frame uses global point coordinates from CGDisplayBounds).
public struct TopologyScreen: Equatable, Sendable {
    public let uuid: String
    public let name: String
    public let frame: CGRect
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Rotation angle (0/90/180/270).
    public let rotation: Int
    /// Whether the display belongs to a mirrored set.
    public let isMirrored: Bool
    /// Whether built-in (CGDisplayIsBuiltin; nil = unread). Presentation only (arrangement diagram notch), excluded from identity.
    public let isBuiltin: Bool?

    public init(uuid: String, name: String, frame: CGRect, pixelWidth: Int, pixelHeight: Int,
                rotation: Int, isMirrored: Bool, isBuiltin: Bool? = nil) {
        self.uuid = uuid; self.name = name; self.frame = frame
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.rotation = rotation; self.isMirrored = isMirrored; self.isBuiltin = isBuiltin
    }
}

/// An edge of a display (relative neighbor location: left/right/top/bottom).
public enum TopologySide: String, CaseIterable, Sendable {
    case left, right, above, below
}

/// Topology identity: canonical description + the stable topology key uniquely determined by it.
/// Identity elements (spec §3.1): UUID set + adjacency arrangement (neighbors touching each edge, ordered along that edge) + each display's rotation;
/// resolution, edge offsets, and main display (coordinate origin) are excluded: only contact and edge ordering matter, not coordinate values themselves.
public struct TopologyIdentity: Hashable, Sendable {
    /// Contact tolerance (points): absorb coordinate rounding; edge overlap must also exceed it, so corner-only contact is not adjacency.
    public static let adjacencyTolerance: CGFloat = 2

    /// Human-readable canonical description (independent of enumeration order; stored alongside data for diagnosis).
    public let canonicalDescription: String
    /// Stable topology key: canonical-description hash (32 lowercase hex characters), suitable as a file/directory name.
    public let key: String
    /// Display UUID set (lexicographic order).
    public let displayUUIDs: [String]

    init(screens: [TopologyScreen]) {
        let sorted = screens.sorted { $0.uuid < $1.uuid }
        displayUUIDs = sorted.map(\.uuid)
        let lines = sorted.map { s -> String in
            var parts = [s.uuid, "rot=\(Self.normalizedRotation(s.rotation))"]
            for side in TopologySide.allCases {
                let neighbors = Self.neighbors(of: s, on: side, among: sorted)
                if !neighbors.isEmpty { parts.append("\(side.rawValue)=[\(neighbors.joined(separator: ","))]") }
            }
            return parts.joined(separator: " ")
        }
        canonicalDescription = (["topology v1"] + lines).joined(separator: "\n")
        key = Self.hash(canonicalDescription)
    }

    /// UUIDs of neighbors touching a screen edge, ordered along it (top to bottom on left/right; left to right on top/bottom).
    static func neighbors(of screen: TopologyScreen, on side: TopologySide,
                          among all: [TopologyScreen]) -> [String] {
        let a = screen.frame, tol = adjacencyTolerance
        return all.filter { other in
            guard other.uuid != screen.uuid else { return false }
            let b = other.frame
            switch side {
            case .left: return abs(b.maxX - a.minX) <= tol && overlap(a.minY, a.maxY, b.minY, b.maxY) > tol
            case .right: return abs(b.minX - a.maxX) <= tol && overlap(a.minY, a.maxY, b.minY, b.maxY) > tol
            case .above: return abs(b.maxY - a.minY) <= tol && overlap(a.minX, a.maxX, b.minX, b.maxX) > tol
            case .below: return abs(b.minY - a.maxY) <= tol && overlap(a.minX, a.maxX, b.minX, b.maxX) > tol
            }
        }
        .sorted { side == .left || side == .right ? $0.frame.midY < $1.frame.midY : $0.frame.midX < $1.frame.midX }
        .map(\.uuid)
    }

    private static func overlap(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> CGFloat {
        min(a1, b1) - max(a0, b0)
    }

    /// Normalize rotation to 0/90/180/270.
    static func normalizedRotation(_ degrees: Int) -> Int {
        let r = ((degrees % 360) + 360) % 360
        return (r + 45) / 90 % 4 * 90
    }

    /// Lowercase hex of the first 128 bits of SHA-256 (fixed length 32, filename-safe).
    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Topology presentation data (spec §3.2): arrangement diagram and default alias; refreshed on preset save, excluded from identity.
public struct TopologyDisplayInfo: Codable, Equatable, Sendable {
    public var uuid: String
    public var name: String
    /// Most recently observed frame (global point coordinates).
    public var frame: SnapshotDisplayFrame
    /// Resolution (pixels).
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var rotation: Int
    /// Whether built-in (ui-refactor ticket 04: draw a notch). Filled from live data on preset save; missing in old data → nil (render as external, without notch).
    /// Excluded from topology identity, like other presentation data (TopologyIdentity uses only UUID/adjacency/rotation).
    public var isBuiltin: Bool?

    public init(uuid: String, name: String, frame: SnapshotDisplayFrame,
                pixelWidth: Int, pixelHeight: Int, rotation: Int, isBuiltin: Bool? = nil) {
        self.uuid = uuid; self.name = name; self.frame = frame
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.rotation = rotation
        self.isBuiltin = isBuiltin
    }
}

/// One observed topology: identity + presentation data + mirroring flag.
public struct ObservedTopology: Sendable {
    public let identity: TopologyIdentity
    /// Presentation data ordered left to right, then top to bottom.
    public let displays: [TopologyDisplayInfo]
    /// Any display belongs to a mirrored set (spec §3.3: suppress prompts/auto restore and prohibit saving).
    public let isMirrored: Bool

    public init(screens: [TopologyScreen]) {
        identity = TopologyIdentity(screens: screens)
        displays = screens
            .sorted { ($0.frame.minX, $0.frame.minY, $0.uuid) < ($1.frame.minX, $1.frame.minY, $1.uuid) }
            .map {
                TopologyDisplayInfo(
                    uuid: $0.uuid, name: $0.name,
                    frame: SnapshotDisplayFrame(x: $0.frame.minX, y: $0.frame.minY,
                                                w: $0.frame.width, h: $0.frame.height),
                    pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight,
                    rotation: TopologyIdentity.normalizedRotation($0.rotation),
                    isBuiltin: $0.isBuiltin)
            }
        isMirrored = screens.contains(where: \.isMirrored)
    }
}
