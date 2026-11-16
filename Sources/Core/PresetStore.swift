import Foundation
import Localization

// Preset storage replaces the legacy live/history layout (spec §3.2/§4.1/§4.2/§4.4); old files are not read.
// Each <presets>/<topology-key>/ directory contains topology.json metadata, one preset-<id>.json per preset,
// and an independent undo.json. A single autoPresetID in metadata enforces at most one Auto Preset. Writes
// are atomic. Malformed files are quarantined; unsupported versions remain untouched. Read-modify-write
// holds both an in-process NSLock and cross-process .write.lock flock.

public let presetSchemaVersion = 1

/// A saved Preset (spec §4.1).
public struct Preset: Equatable, Sendable {
    public let id: String
    public var name: String
    public var savedAt: Date
    public var isAuto: Bool
    public var snapshot: Snapshot
}

/// All stored records for one topology.
public struct PresetTopology: Equatable, Sendable {
    public let key: String
    /// Canonical topology description; empty when metadata is corrupt.
    public var canonicalDescription: String
    /// Display metadata refreshed on save or overwrite (spec §3.2).
    public var displays: [TopologyDisplayInfo]
    /// User alias; nil falls back to display names.
    public var alias: String?
    /// Presets sorted by save time, then name for equal timestamps.
    public var presets: [Preset]
    /// Last restored preset ID; nil when that preset is deleted or unreadable (spec §4.4).
    public var lastRestoredPresetID: String?

    public var autoPreset: Preset? { presets.first(where: \.isAuto) }
}

public enum PresetStoreError: Error, Equatable {
    /// The requested preset does not exist under this topology.
    case presetNotFound(topologyKey: String, presetID: String)
    /// A preset with this name already exists in the topology (spec §4.1).
    case duplicateName(String)
    /// The name is empty after trimming whitespace.
    case emptyName
    /// Neither topology metadata nor presets exist.
    case topologyNotFound(String)
    /// Saving is disabled while displays are mirrored (spec §3.3).
    case mirrored
    /// Another operation replaced the original snapshot during editing; never overwrite it silently.
    case snapshotChanged
}

public struct PresetStore: Sendable {
    /// Root preset directory.
    public let directory: URL
    private let files: SnapshotStore
    private let log: LogWriting?
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String
    /// Serialize in-process read-modify-write across UI and restore threads. Cross-process writers also
    /// acquire flock on writeLockURL; see acquireWriteLock.
    private static let processWriteLock = NSLock()

    public init(directory: URL, log: LogWriting? = nil,
                now: @escaping @Sendable () -> Date = Date.init,
                makeID: @escaping @Sendable () -> String = { UUID().uuidString }) {
        self.directory = directory
        self.files = SnapshotStore(directory: directory, log: log)
        self.log = log
        self.now = now
        self.makeID = makeID
    }

    /// Default directory: ~/Library/Application Support/Winductor/presets/.
    public static var defaultDirectory: URL {
        SnapshotStore.applicationSupportRoot().appendingPathComponent("presets", isDirectory: true)
    }

    // MARK: Reading

    /// List all topologies, including metadata-only records; exclude undo-only directories.
    public func topologies() -> [PresetTopology] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted()
            .compactMap(topology(key:))
    }

    /// Read one topology; return nil when the directory or both metadata and presets are absent.
    public func topology(key: String) -> PresetTopology? {
        let meta = loadMeta(key: key)
        let records = loadPresetFiles(key: key)
        guard meta != nil || !records.isEmpty else { return nil }
        let presets = records
            .map { Preset(id: $0.id, name: $0.name, savedAt: $0.savedAt,
                          isAuto: $0.id == meta?.autoPresetID, snapshot: $0.snapshot) }
            .sorted { ($0.savedAt, $0.name) < ($1.savedAt, $1.name) }
        return PresetTopology(
            key: key,
            canonicalDescription: meta?.canonicalDescription ?? "",
            displays: meta?.displays ?? [],
            alias: meta?.alias,
            presets: presets,
            lastRestoredPresetID: presets.contains { $0.id == meta?.lastRestoredPresetID }
                ? meta?.lastRestoredPresetID : nil)
    }

    // MARK: Writing

    /// Add a preset to the observed topology and refresh display metadata. The first preset becomes
    /// Auto (spec §4.2). Trim names and reject duplicates within the topology.
    @discardableResult
    public func addPreset(name: String, snapshot: Snapshot, topology: ObservedTopology) throws -> Preset {
        let held = try acquireWriteLock(); defer { held.release() }
        guard !topology.isMirrored else { throw PresetStoreError.mirrored }
        let key = topology.identity.key
        let existing = loadPresetFiles(key: key)
        let name = try validatedName(name, among: existing, excluding: nil)
        let record = PresetFile(version: presetSchemaVersion, id: makeID(), name: name,
                                savedAt: now(), snapshot: snapshot)
        try writePresetFile(record, key: key)
        var meta = loadMeta(key: key) ?? TopologyMeta(key: key)
        meta.refresh(from: topology)
        let isAuto = existing.isEmpty
        if isAuto { meta.autoPresetID = record.id }
        try writeMeta(meta)
        log?.write("[preset] action=add topology=\(key) preset=\(record.id) result=ok detail=auto=\(isAuto)")
        return Preset(id: record.id, name: name, savedAt: record.savedAt, isAuto: isAuto, snapshot: snapshot)
    }

    /// Overwrite a preset in the observed topology, preserving its name and Auto flag while refreshing
    /// the snapshot, timestamp and display metadata (spec §4.2). The caller enforces the
    /// current-topology requirement.
    @discardableResult
    public func overwritePreset(id: String, snapshot: Snapshot, topology: ObservedTopology) throws -> Preset {
        let held = try acquireWriteLock(); defer { held.release() }
        guard !topology.isMirrored else { throw PresetStoreError.mirrored }
        let key = topology.identity.key
        var meta = try metaForExistingPreset(id, key: key)
        guard var record = loadPresetFiles(key: key).first(where: { $0.id == id }) else {
            throw PresetStoreError.presetNotFound(topologyKey: key, presetID: id)
        }
        record.snapshot = snapshot
        record.savedAt = now()
        try writePresetFile(record, key: key)
        meta.refresh(from: topology)
        try writeMeta(meta)
        log?.write("[preset] action=overwrite topology=\(key) preset=\(id) result=ok")
        return Preset(id: id, name: record.name, savedAt: record.savedAt,
                      isAuto: meta.autoPresetID == id, snapshot: snapshot)
    }

    /// Rename uniquely within a topology; the existing name is a no-op (spec §4.1).
    public func renamePreset(id: String, topologyKey key: String, to newName: String) throws {
        let held = try acquireWriteLock(); defer { held.release() }
        let records = loadPresetFiles(key: key)
        guard var record = records.first(where: { $0.id == id }) else {
            throw PresetStoreError.presetNotFound(topologyKey: key, presetID: id)
        }
        record.name = try validatedName(newName, among: records, excluding: id)
        try writePresetFile(record, key: key)
        log?.write("[preset] action=rename topology=\(key) preset=\(id) result=ok")
    }

    /// Set Auto exclusively within the topology. Clearing a non-Auto preset is a no-op (spec §4.2).
    public func setAuto(_ isAuto: Bool, presetID: String, topologyKey key: String) throws {
        let held = try acquireWriteLock(); defer { held.release() }
        var meta = try metaForExistingPreset(presetID, key: key)
        if isAuto {
            meta.autoPresetID = presetID
        } else if meta.autoPresetID == presetID {
            meta.autoPresetID = nil
        }
        try writeMeta(meta)
        log?.write("[preset] action=set-auto topology=\(key) preset=\(presetID) result=ok detail=auto=\(isAuto)")
    }

    /// Delete without transferring Auto status; clear the last-restored reference when applicable.
    /// Deleting the final preset also removes the topology record (spec §4.2).
    public func deletePreset(id: String, topologyKey key: String) throws {
        let held = try acquireWriteLock(); defer { held.release() }
        var meta = try metaForExistingPreset(id, key: key)
        try FileManager.default.removeItem(at: presetURL(key, id: id))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: topologyDirectory(key).path)
        // Unsupported preset versions still count as records; inability to decode must not delete them.
        if !remaining.contains(where: { $0.hasPrefix("preset-") && $0.hasSuffix(".json") }) {
            try removeTopologyRecords(key: key)
        } else if meta.autoPresetID == id || meta.lastRestoredPresetID == id {
            if meta.autoPresetID == id { meta.autoPresetID = nil }
            if meta.lastRestoredPresetID == id { meta.lastRestoredPresetID = nil }
            try writeMeta(meta)
        }
        log?.write("[preset] action=delete topology=\(key) preset=\(id) result=ok")
    }

    /// Delete topology metadata and presets, preserving the independent undo snapshot.
    public func deleteTopology(key: String) throws {
        let held = try acquireWriteLock(); defer { held.release() }
        guard topology(key: key) != nil else { throw PresetStoreError.topologyNotFound(key) }
        try removeTopologyRecords(key: key)
        log?.write("[preset] action=delete-topology topology=\(key) result=ok")
    }

    /// The caller holds the write lock. Undo-only directories do not appear in topology listings.
    private func removeTopologyRecords(key: String) throws {
        let folder = topologyDirectory(key)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        for name in names where name == "topology.json" || (name.hasPrefix("preset-") && name.hasSuffix(".json")) {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        if try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Save an editing draft independently of connected displays, preserving aliases, names and Auto status.
    public func saveEditedSnapshot(id: String, topologyKey key: String,
                                   original: Snapshot, snapshot: Snapshot) throws {
        let held = try acquireWriteLock(); defer { held.release() }
        guard var record = loadPresetFiles(key: key).first(where: { $0.id == id }) else {
            throw PresetStoreError.presetNotFound(topologyKey: key, presetID: id)
        }
        guard record.snapshot == original else { throw PresetStoreError.snapshotChanged }
        record.snapshot = snapshot
        record.savedAt = now()
        try writePresetFile(record, key: key)
        log?.write("[preset] action=edit topology=\(key) preset=\(id) result=ok")
    }

    /// Trim the alias; an empty alias restores the default display-name title (spec §3.2).
    public func setAlias(_ alias: String?, topologyKey key: String) throws {
        let held = try acquireWriteLock(); defer { held.release() }
        guard topology(key: key) != nil else { throw PresetStoreError.topologyNotFound(key) }
        var meta = loadMeta(key: key) ?? TopologyMeta(key: key)
        let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        meta.alias = trimmed.isEmpty ? nil : trimmed
        try writeMeta(meta)
        log?.write("[preset] action=alias topology=\(key) result=ok")
    }

    /// Record the last restored preset, which is the verifier's default baseline (spec §4.4).
    public func recordRestored(presetID: String, topologyKey key: String) throws {
        let held = try acquireWriteLock(); defer { held.release() }
        var meta = try metaForExistingPreset(presetID, key: key)
        meta.lastRestoredPresetID = presetID
        try writeMeta(meta)
        log?.write("[preset] action=record-restored topology=\(key) preset=\(presetID) result=ok")
    }

    // MARK: Write lock

    /// Cross-process lock file under the storage root; it cannot be listed as a topology directory.
    /// Every app and CLI writer holds flock(LOCK_EX) during read-modify-write.
    public var writeLockURL: URL {
        directory.appendingPathComponent(".write.lock")
    }

    /// Held write lock; release flock before the in-process lock.
    private struct WriteLockHold {
        let fd: Int32

        func release() {
            flock(fd, LOCK_UN)
            close(fd)
            PresetStore.processWriteLock.unlock()
        }
    }

    /// Acquire NSLock first to serialize local writers, then block on flock for cross-process writers.
    private func acquireWriteLock() throws -> WriteLockHold {
        Self.processWriteLock.lock()
        func fail(_ what: String, _ code: Int32) -> Error {
            Self.processWriteLock.unlock()
            return NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                           userInfo: [NSLocalizedDescriptionKey: "\(what) \(writeLockURL.lastPathComponent) failed"])
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            Self.processWriteLock.unlock()
            throw error
        }
        let fd = open(writeLockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw fail("open", errno) }
        while flock(fd, LOCK_EX) != 0 {
            let code = errno
            guard code == EINTR else {
                close(fd)
                throw fail("flock", code)
            }
        }
        return WriteLockHold(fd: fd)
    }

    /// Trim and validate uniqueness; excluding identifies the preset being renamed.
    private func validatedName(_ raw: String, among records: [PresetFile], excluding id: String?) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw PresetStoreError.emptyName }
        guard !records.contains(where: { $0.name == name && $0.id != id }) else {
            throw PresetStoreError.duplicateName(name)
        }
        return name
    }

    /// Require an existing preset; missing or corrupt metadata starts from empty metadata.
    private func metaForExistingPreset(_ presetID: String, key: String) throws -> TopologyMeta {
        guard loadPresetFiles(key: key).contains(where: { $0.id == presetID }) else {
            throw PresetStoreError.presetNotFound(topologyKey: key, presetID: presetID)
        }
        return loadMeta(key: key) ?? TopologyMeta(key: key)
    }

    // MARK: Undo snapshot

    /// One undo snapshot per topology, written before restore and read by undo.
    public func undoURL(topologyKey key: String) -> URL {
        topologyDirectory(key).appendingPathComponent("undo.json")
    }

    /// Quarantine using SnapshotStore semantics: rename to <original>.corrupt-<timestamp>.
    @discardableResult
    public func quarantine(_ url: URL) -> URL? {
        files.quarantine(url)
    }

    // MARK: Paths

    private func topologyDirectory(_ key: String) -> URL {
        directory.appendingPathComponent(key, isDirectory: true)
    }

    private func metaURL(_ key: String) -> URL {
        topologyDirectory(key).appendingPathComponent("topology.json")
    }

    private func presetURL(_ key: String, id: String) -> URL {
        topologyDirectory(key).appendingPathComponent("preset-\(id).json")
    }

    // MARK: File encoding and decoding

    private func loadMeta(key: String) -> TopologyMeta? {
        decodeFile(metaURL(key), as: TopologyMeta.self)
    }

    private func loadPresetFiles(key: String) -> [PresetFile] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: topologyDirectory(key).path) else {
            return []
        }
        return names
            .filter { $0.hasPrefix("preset-") && $0.hasSuffix(".json") }
            .sorted()
            .compactMap { decodeFile(topologyDirectory(key).appendingPathComponent($0), as: PresetFile.self) }
    }

    private func writeMeta(_ meta: TopologyMeta) throws {
        try SnapshotStore.atomicWrite(try Self.encode(meta), to: metaURL(meta.key))
    }

    private func writePresetFile(_ record: PresetFile, key: String) throws {
        try SnapshotStore.atomicWrite(try Self.encode(record), to: presetURL(key, id: record.id))
    }

    /// Missing files return nil. Unsupported file/snapshot versions remain in place; corrupt files are
    /// quarantined before returning nil.
    private func decodeFile<T: VersionedFile>(_ url: URL, as type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let found = try decoder.decode(VersionPeek.self, from: data).version
            guard found == presetSchemaVersion else {
                log?.write("[preset] action=load path=\(url.lastPathComponent) result=fail "
                    + "detail=unsupported-version found=\(found) supported=\(presetSchemaVersion) rejected-without-migration")
                return nil
            }
            let value = try decoder.decode(T.self, from: data)
            if let snapshotVersion = value.embeddedSnapshotVersion, snapshotVersion != snapshotSchemaVersion {
                log?.write("[preset] action=load path=\(url.lastPathComponent) result=fail "
                    + "detail=unsupported-snapshot-version found=\(snapshotVersion) supported=\(snapshotSchemaVersion) rejected-without-migration")
                return nil
            }
            return value
        } catch {
            let moved = files.quarantine(url)
            log?.write("[preset] action=quarantine path=\(url.lastPathComponent) result=ok "
                + "detail=corrupt → \(moved?.lastPathComponent ?? "quarantine-failed")")
            return nil
        }
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }
}

// MARK: Persisted records

private struct VersionPeek: Decodable { let version: Int }

private protocol VersionedFile: Codable {
    /// Embedded snapshot schema version; nil when no snapshot is embedded.
    var embeddedSnapshotVersion: Int? { get }
}

/// topology.json
private struct TopologyMeta: VersionedFile {
    var version = presetSchemaVersion
    var key: String
    var canonicalDescription = ""
    var displays: [TopologyDisplayInfo] = []
    var alias: String?
    var autoPresetID: String?
    var lastRestoredPresetID: String?

    init(key: String) { self.key = key }

    var embeddedSnapshotVersion: Int? { nil }

    mutating func refresh(from topology: ObservedTopology) {
        canonicalDescription = topology.identity.canonicalDescription
        displays = topology.displays
    }
}

/// preset-<id>.json
private struct PresetFile: VersionedFile {
    var version: Int
    var id: String
    var name: String
    var savedAt: Date
    var snapshot: Snapshot

    var embeddedSnapshotVersion: Int? { snapshot.version }
}

public extension PresetStoreError {
    /// User-facing explanation; String(describing:) retains stable diagnostic enum identifiers.
    func message(localization: Localization = L10n.current) -> String {
        switch self {
        case .presetNotFound: return localization.text("error.missing", table: "Presets")
        case .duplicateName(let name): return localization.format("error.duplicate", table: "Presets", name)
        case .emptyName: return localization.text("error.empty", table: "Presets")
        case .topologyNotFound: return localization.text("error.arrangement", table: "Presets")
        case .mirrored: return localization.text("error.mirrored", table: "Presets")
        case .snapshotChanged: return localization.text("error.changed", table: "Presets")
        }
    }
}
