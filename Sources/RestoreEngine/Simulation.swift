import Core
import CoreGraphics
import Foundation
import SnapshotEngine
import SpaceAdapter

// Dry-run Restore using JSON fixtures for displays, Spaces, and live windows. Run production matching and all four layers, recording actions instead of AX/SLS writes. Save Undo Snapshots only in the supplied temporary store. Fixture bounds are absolute global points; the pipeline normalizes them.

// MARK: - Fixture model

public struct SimulatedTopologyFixture: Codable, Equatable, Sendable {
    public struct Display: Codable, Equatable, Sendable {
        public var uuid: String
        public var x: Double, y: Double, w: Double, h: Double
        /// Captured rotation (0/90/180/270, spec §7.2), defaulting to zero.
        public var rotation: Int

        public init(uuid: String, x: Double, y: Double, w: Double, h: Double, rotation: Int = 0) {
            self.uuid = uuid; self.x = x; self.y = y; self.w = w; self.h = h
            self.rotation = rotation
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uuid = try c.decode(String.self, forKey: .uuid)
            x = try c.decode(Double.self, forKey: .x)
            y = try c.decode(Double.self, forKey: .y)
            w = try c.decode(Double.self, forKey: .w)
            h = try c.decode(Double.self, forKey: .h)
            rotation = try c.decodeIfPresent(Int.self, forKey: .rotation) ?? 0
        }
    }

    public struct Space: Codable, Equatable, Sendable {
        public var displayUUID: String
        public var spaceID: Int64
        public var index: Int
        /// Space kind: 0 is a user desktop, 4 is fullscreen (spec §5.1).
        public var kind: Int

        public init(displayUUID: String, spaceID: Int64, index: Int, kind: Int) {
            self.displayUUID = displayUUID; self.spaceID = spaceID
            self.index = index; self.kind = kind
        }
    }

    public struct Window: Codable, Equatable, Sendable {
        public var windowID: UInt32
        public var pid: Int32
        public var bundleID: String
        /// kCGWindowName semantics; nil models missing Screen Recording permission.
        public var title: String?
        /// Absolute global bounds matching kCGWindowBounds.
        public var x: Double, y: Double, w: Double, h: Double
        /// kCGWindowIsOnscreen, default false: CG omits this key for offscreen windows.
        public var onscreen: Bool
        /// AX minimized state for offscreen detection, default false.
        public var minimized: Bool
        /// AXFullScreen state, default false.
        public var fullScreen: Bool
        /// Current Space membership, matching spaceIDsByWindowID.
        public var spaceID: Int64

        public init(windowID: UInt32, pid: Int32, bundleID: String, title: String? = nil,
                    x: Double, y: Double, w: Double, h: Double,
                    onscreen: Bool = false, minimized: Bool = false, fullScreen: Bool = false,
                    spaceID: Int64) {
            self.windowID = windowID; self.pid = pid; self.bundleID = bundleID; self.title = title
            self.x = x; self.y = y; self.w = w; self.h = h
            self.onscreen = onscreen; self.minimized = minimized; self.fullScreen = fullScreen
            self.spaceID = spaceID
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            windowID = try c.decode(UInt32.self, forKey: .windowID)
            pid = try c.decode(Int32.self, forKey: .pid)
            bundleID = try c.decode(String.self, forKey: .bundleID)
            title = try c.decodeIfPresent(String.self, forKey: .title)
            x = try c.decode(Double.self, forKey: .x)
            y = try c.decode(Double.self, forKey: .y)
            w = try c.decode(Double.self, forKey: .w)
            h = try c.decode(Double.self, forKey: .h)
            onscreen = try c.decodeIfPresent(Bool.self, forKey: .onscreen) ?? false
            minimized = try c.decodeIfPresent(Bool.self, forKey: .minimized) ?? false
            fullScreen = try c.decodeIfPresent(Bool.self, forKey: .fullScreen) ?? false
            spaceID = try c.decode(Int64.self, forKey: .spaceID)
        }
    }

    public struct Layers: Codable, Equatable, Sendable {
        public var bridge: Bool
        public var fullscreen: Bool
        public var minimized: Bool

        public init(bridge: Bool = true, fullscreen: Bool = true, minimized: Bool = true) {
            self.bridge = bridge; self.fullscreen = fullscreen; self.minimized = minimized
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bridge = try c.decodeIfPresent(Bool.self, forKey: .bridge) ?? true
            fullscreen = try c.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? true
            minimized = try c.decodeIfPresent(Bool.self, forKey: .minimized) ?? true
        }
    }

    public var displays: [Display]
    public var spaces: [Space]
    public var windows: [Window]
    public var layers: Layers

    public init(displays: [Display], spaces: [Space], windows: [Window], layers: Layers = Layers()) {
        self.displays = displays; self.spaces = spaces; self.windows = windows; self.layers = layers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displays = try c.decode([Display].self, forKey: .displays)
        spaces = try c.decode([Space].self, forKey: .spaces)
        windows = try c.decode([Window].self, forKey: .windows)
        layers = try c.decodeIfPresent(Layers.self, forKey: .layers) ?? Layers()
    }

    /// Fixture topology identity uses the same synthesized displays as the dry-run pipeline; simulate-restore uses it to find presets.
    public var topologyIdentity: TopologyIdentity {
        let seams = SimulatedSeams(fixture: self)
        return Displays.topologyIdentity(of: seams.displays(), rotation: { seams.rotation(for: $0) })
    }
}

// MARK: - Action recording

public struct SimulatedBridgeMove: Equatable, Sendable {
    public let windowIDs: [UInt32]
    public let spaceID: Int64
}

public struct SimulatedGeometryWrite: Equatable, Sendable {
    public let windowID: UInt32
    public let position: CGPoint
    public let size: CGSize
}

public struct SimulatedToggleWrite: Equatable, Sendable {
    public let windowID: UInt32
    public let value: Bool
}

/// Dry-run actions the real pipeline would perform through AX/SLS.
public struct SimulatedActionLog: Equatable, Sendable {
    public var bridgeMoves: [SimulatedBridgeMove] = []
    public var minimizedDirectMoves: [SimulatedBridgeMove] = []
    public var geometryWrites: [SimulatedGeometryWrite] = []
    public var fullscreenSets: [SimulatedToggleWrite] = []
    public var minimizeSets: [SimulatedToggleWrite] = []
}

// MARK: - Injected adapters (record all writes in one implementation)

final class SimulatedSeams: SpaceBridge, @unchecked Sendable {
    private let fixture: SimulatedTopologyFixture
    private let lock = NSLock()
    private(set) var actionLog = SimulatedActionLog()
    private var spaceEntries: [SpaceEntry]
    private var windowSpaces: [UInt32: Int64]
    /// Synthetic display IDs are fixture index + 1. Frame/UUID/rotation stay associated; contract sorting only changes Displays.Info array order.
    private let displayByID: [CGDirectDisplayID: SimulatedTopologyFixture.Display]

    init(fixture: SimulatedTopologyFixture) {
        self.fixture = fixture
        self.spaceEntries = fixture.spaces.map {
            SpaceEntry(spaceID: $0.spaceID, displayUUID: $0.displayUUID, index: $0.index, kind: $0.kind)
        }
        self.windowSpaces = Dictionary(fixture.windows.map { ($0.windowID, $0.spaceID) },
                                       uniquingKeysWith: { first, _ in first })
        var byID: [CGDirectDisplayID: SimulatedTopologyFixture.Display] = [:]
        for (i, d) in fixture.displays.enumerated() { byID[CGDirectDisplayID(i + 1)] = d }
        self.displayByID = byID
    }

    /// Match Displays.active ordering by origin.x, then origin.y.
    func displays() -> [Displays.Info] {
        fixture.displays.enumerated().map { i, d in
            Displays.Info(id: CGDirectDisplayID(i + 1),
                          bounds: CGRect(x: d.x, y: d.y, width: d.w, height: d.h),
                          uuid: d.uuid)
        }
        .sorted { ($0.bounds.minX, $0.bounds.minY) < ($1.bounds.minX, $1.bounds.minY) }
    }

    func rotation(for id: CGDirectDisplayID) -> Int {
        displayByID[id]?.rotation ?? 0
    }

    /// Append under lock: eight concurrent L1 lanes would lose records with unlocked read-and-replace.
    private func append<T>(_ keyPath: WritableKeyPath<SimulatedActionLog, [T]>, _ values: [T]) {
        lock.lock(); defer { lock.unlock() }
        actionLog[keyPath: keyPath] += values
    }
}

extension SimulatedSeams: SpaceProviding {
    public func managedSpaces() throws -> [SpaceEntry] {
        lock.lock(); defer { lock.unlock() }
        return spaceEntries
    }

    public func spaceIDsByWindowID() throws -> [UInt32: Int64] {
        lock.lock(); defer { lock.unlock() }
        return windowSpaces
    }
}

extension SimulatedSeams {
    public func isLayerAvailable(_ layer: SpaceLayer) -> Bool {
        switch layer {
        case .bridge: return fixture.layers.bridge
        case .fullscreen: return fixture.layers.fullscreen
        case .minimized: return fixture.layers.minimized
        }
    }

    @discardableResult
    public func moveWindowsToSpace(windowIDs wids: [UInt32], spaceID: Int64) throws -> Bool {
        append(\.bridgeMoves, [SimulatedBridgeMove(windowIDs: wids, spaceID: spaceID)])
        lock.lock(); defer { lock.unlock() }
        for wid in wids { windowSpaces[wid] = spaceID }
        return true
    }

    @discardableResult
    public func tryMoveMinimized(windowIDs wids: [UInt32], spaceID: Int64) throws -> Set<UInt32> {
        append(\.minimizedDirectMoves, [SimulatedBridgeMove(windowIDs: wids, spaceID: spaceID)])
        return Set(wids)
    }
    func activeSpaceIDs() throws -> Set<Int64> { [] }
    /// Dry runs have no runtime no-op flags to clear.
    func beginRestoreRound() {}
}

extension SimulatedSeams: WindowEnumerating {
    public func sample() -> [CGWindowSample] {
        fixture.windows.map {
            CGWindowSample(windowID: $0.windowID, pid: $0.pid, bundleID: $0.bundleID,
                           title: $0.title,
                           bounds: CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h),
                           isOnscreen: $0.onscreen)
        }
    }
}

extension SimulatedSeams: WindowAXProbing {
    public func probe(pid: Int32, windowID: UInt32) -> WindowAXState {
        let w = fixture.windows.first { $0.windowID == windowID }
        return WindowAXState(minimized: w?.minimized ?? false, fullScreen: w?.fullScreen ?? false)
    }
}

extension SimulatedSeams: WindowGeometryWriting {
    public func apply(windowID: UInt32, position: CGPoint, size: CGSize) throws {
        append(\.geometryWrites, [SimulatedGeometryWrite(windowID: windowID,
                                                                  position: position, size: size)])
    }
}

extension SimulatedSeams: WindowFullScreenWriting {
    public func setFullScreen(windowID wid: UInt32, _ fullScreen: Bool) throws {
        append(\.fullscreenSets, [SimulatedToggleWrite(windowID: wid, value: fullScreen)])
        lock.lock(); defer { lock.unlock() }
        guard fullScreen,
              let current = spaceEntries.first(where: { $0.spaceID == windowSpaces[wid] }) else { return }
        let id = (spaceEntries.map(\.spaceID).max() ?? 0) + 1
        let index = (spaceEntries.filter { $0.displayUUID == current.displayUUID }.map(\.index).max() ?? 0) + 1
        spaceEntries.append(SpaceEntry(spaceID: id, displayUUID: current.displayUUID, index: index,
                                       kind: SpaceKind.fullscreen))
        windowSpaces[wid] = id
    }
}

extension SimulatedSeams: WindowMinimizeWriting {
    public func setMinimized(windowID wid: UInt32, _ minimized: Bool) throws {
        append(\.minimizeSets, [SimulatedToggleWrite(windowID: wid, value: minimized)])
    }
}

// MARK: - Dry-run entry point

public enum SimulatedRestore {
    /// Run one production Restore against fixture state, saving its Undo Snapshot in the supplied temporary directory. Return the report and recorded actions; startup errors match restore().
    public static func run(snapshot: Snapshot,
                           fixture: SimulatedTopologyFixture,
                           log: LogWriting?,
                           storeDirectory: URL) throws -> (RestoreReport, SimulatedActionLog) {
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let seams = SimulatedSeams(fixture: fixture)
        let engine = RestoreEngine(
            store: PresetStore(directory: storeDirectory, log: log),
            spaces: seams,
            enumerator: seams,
            ax: seams,
            geometry: seams,
            fullscreen: seams,
            minimize: seams,
            fullscreenSettleSeconds: 0,
            displaysProvider: { seams.displays() },
            rotationProvider: { seams.rotation(for: $0) },
            log: log)
        let report = try engine.restore(snapshot: snapshot)
        return (report, seams.actionLog)
    }
}
