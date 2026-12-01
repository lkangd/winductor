import Foundation

// Schema.swift — snapshot schema v1 (fields from spec §7.3). Owned by ticket 11.
// Naming: SnapshotSpace is the persisted representation, deliberately distinct from Seams.SpaceEntry (runtime seam, tickets 12/13)
// to avoid conflating persistence with runtime representations under one concept's name.
// Field rules (used by later tickets 12/14 for persistence/restore; do not change without coordination):
//   - Fullscreen apps are carried by kind=fullscreen Spaces in fullscreenAppBundleID, not windows (spec §7.3).
//   - Minimized windows still record spaceIndex (needed for L4 restore); app hidden state is not persisted.
//   - Refer to Spaces by index (SLS Space IDs change on restart and are not persisted).
//   - x/y/w/h are proportions normalized to the owning display's CGDisplayBounds (spec §7.2).

public let snapshotSchemaVersion = 1

public enum SnapshotSchemaError: Error, Equatable {
    /// Unknown higher version: reject and log, without migration (spec §7.3).
    case unsupportedVersion(found: Int, supported: Int)
    /// version < 1: nonexistent schema version; also reject.
    case invalidVersion(found: Int)
}

public struct Snapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var capturedAt: Date
    public var topology: [TopologyDisplay]
    public var spaces: [SnapshotSpace]
    public var windows: [SnapshotWindow]

    public init(capturedAt: Date, topology: [TopologyDisplay],
                spaces: [SnapshotSpace], windows: [SnapshotWindow]) {
        self.version = snapshotSchemaVersion
        self.capturedAt = capturedAt
        self.topology = topology
        self.spaces = spaces
        self.windows = windows
    }
}

public struct TopologyDisplay: Codable, Equatable, Sendable {
    public var uuid: String
    public var localizedName: String
    public var frame: SnapshotDisplayFrame
    public var orientation: Int
    public init(uuid: String, localizedName: String, frame: SnapshotDisplayFrame, orientation: Int) {
        self.uuid = uuid; self.localizedName = localizedName
        self.frame = frame; self.orientation = orientation
    }
}

/// Display frame (spec §7.3 example fields x/y/w/h; absolute point coordinates).
public struct SnapshotDisplayFrame: Codable, Equatable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }
}

public struct SnapshotSpace: Codable, Equatable, Sendable {
    public var displayUUID: String
    public var index: Int
    public var kind: SnapshotSpaceKind
    public var fullscreenAppBundleID: String?
    public init(displayUUID: String, index: Int, kind: SnapshotSpaceKind, fullscreenAppBundleID: String?) {
        self.displayUUID = displayUUID; self.index = index
        self.kind = kind; self.fullscreenAppBundleID = fullscreenAppBundleID
    }
}

/// Space kind (spec §7.3: user | fullscreen).
public enum SnapshotSpaceKind: String, Codable, Equatable, Sendable {
    case user
    case fullscreen
}

public struct SnapshotWindow: Codable, Equatable, Sendable {
    public var sessionIdentity: WindowSessionIdentity?
    public var bundleID: String
    public var title: String
    public var siblingIndex: Int
    public var displayUUID: String
    public var spaceIndex: Int
    public var x: Double, y: Double, w: Double, h: Double
    public var minimized: Bool
    public init(bundleID: String, title: String, siblingIndex: Int,
                displayUUID: String, spaceIndex: Int,
                x: Double, y: Double, w: Double, h: Double, minimized: Bool,
                sessionIdentity: WindowSessionIdentity? = nil) {
        self.sessionIdentity = sessionIdentity
        self.bundleID = bundleID; self.title = title; self.siblingIndex = siblingIndex
        self.displayUUID = displayUUID; self.spaceIndex = spaceIndex
        self.x = x; self.y = y; self.w = w; self.h = h; self.minimized = minimized
    }
}

extension Snapshot {
    /// Decode with version guard: inspect version first; reject unknown higher versions without migration (spec §7.3).
    /// Missing version / damaged fields throw DecodingError; callers treat this as parse failure (storage quarantines the file).
    public static func decode(from data: Data) throws -> Snapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        struct VersionPeek: Decodable { let version: Int }
        let peek = try decoder.decode(VersionPeek.self, from: data)
        guard peek.version == snapshotSchemaVersion else {
            throw peek.version > snapshotSchemaVersion
                ? SnapshotSchemaError.unsupportedVersion(found: peek.version, supported: snapshotSchemaVersion)
                : SnapshotSchemaError.invalidVersion(found: peek.version)
        }
        return try decoder.decode(Snapshot.self, from: data)
    }

    /// Encode (the schema's single external encoding format: ISO8601 timestamps, pretty printing, stable key order for readable diffs).
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
