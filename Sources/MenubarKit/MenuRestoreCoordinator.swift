import Localization
import AppKit
import Core
import RestoreEngine
import SnapshotEngine

// Coordinates menu services and TriggerChain. Shared topology/preset data drives status and actions; Save captures off-main and prompts on-main. Restore uses the shared async pipeline and icon decorator; Undo uses LastRestoreUndo. Main Window/settings openers are injected. Screen events refresh the menu and evaluate the chain; outcomes drive Restore popovers. System services are protocol-injected for testing.

/// System notification boundary; production wraps UNUserNotificationCenter, tests record deliveries.
public protocol SystemNotifying: AnyObject {
    func deliver(title: String, body: String)
}

/// Normal/restoring icon boundary. StatusPresenting owns the Not Ready badge.
public protocol StatusIconControlling: AnyObject {
    /// Show the normal icon.
    func showNormalIcon()
    /// Alternate restoring frames until the decorator restores the normal icon.
    func showRestoringIcon()
}

/// Decorate the restorer with restoring/normal icon transitions on every outcome. Layer degradation does not change the icon (spec §8.1).
final class RestoringIconDecorator: SnapshotRestoring, @unchecked Sendable {
    private let inner: SnapshotRestoring
    private let icon: StatusIconControlling

    init(inner: SnapshotRestoring, icon: StatusIconControlling) {
        self.inner = inner
        self.icon = icon
    }

    func restore(snapshot: Snapshot) throws -> RestoreReport {
        Self.runOnMain { [icon] in icon.showRestoringIcon() }
        defer { Self.runOnMain { [icon] in icon.showNormalIcon() } }
        return try inner.restore(snapshot: snapshot)
    }

    func restore(snapshot: Snapshot, preserveUndo: Bool) throws -> RestoreReport {
        Self.runOnMain { [icon] in icon.showRestoringIcon() }
        defer { Self.runOnMain { [icon] in icon.showNormalIcon() } }
        return try inner.restore(snapshot: snapshot, preserveUndo: preserveUndo)
    }

    /// Forward cancellation so topology changes can stop the active round.
    func restore(snapshot: Snapshot, preserveUndo: Bool, cancellation: RestoreCancellation?) throws -> RestoreReport {
        Self.runOnMain { [icon] in icon.showRestoringIcon() }
        defer { Self.runOnMain { [icon] in icon.showNormalIcon() } }
        return try inner.restore(snapshot: snapshot, preserveUndo: preserveUndo, cancellation: cancellation)
    }

    /// Marshal NSStatusItem mutations to the main thread; Restore runs on background queues.
    private static func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}

/// Callback box for two-phase initialization: connect sinks first, then attach self handlers after stored properties are initialized.
private final class NoticeSink<Payload>: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((Payload) -> Void)?

    func set(_ newHandler: @escaping (Payload) -> Void) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    func call(_ notice: Payload) {
        lock.lock()
        let current = handler
        lock.unlock()
        current?(notice)
    }
}

public final class MenuRestoreCoordinator {
    /// Constructed TriggerChain whose onNotice feeds system notification delivery.
    private let localization: Localization
    private let chain: TriggerChain
    private let undo: LastRestoreUndo
    private let notifier: SystemNotifying
    /// Capability status source; production probes SpaceAdapter, tests supply layer values.
    private let capabilityLayers: () -> [CapabilityLayerStatus]
    private let refreshMenu: () -> Void
    private let presetStore: PresetStore
    private let topologyProvider: () -> ObservedTopology
    private let savePreset: SavePresetFlow
    private let openPresetManager: (() -> Void)?
    private let openSettings: (() -> Void)?
    private let overwritePreset: OverwritePresetFlow?
    private var screenParamsObserver: NSObjectProtocol?
    /// Restore popover coordinator, initialized after other properties because its callbacks refer to self.
    private var popovers: RestorePopoverCoordinator?
    /// NSObject-backed menu delegate refreshes items on open. Assign its coordinator only after stored properties are initialized.
    private final class MenuWillOpenCarrier: NSObject, NSMenuDelegate {
        weak var coordinator: MenuRestoreCoordinator?
        func menuWillOpen(_ menu: NSMenu) { coordinator?.refreshItemsInPlace(menu) }
    }
    private let menuWillOpenCarrier: MenuWillOpenCarrier = MenuWillOpenCarrier()

    /// presetStore/topologyProvider are shared by decisions, status, and menus. readiness gates Restore; savePreset supplies the save flow. Optional manager and overwrite actions are disabled when absent; overwrite uses the same flow as Main Window.
    public init(presetStore: PresetStore,
                restorer: SnapshotRestoring,
                spaces: SpaceListProviding?,
                topologyProvider: @escaping () -> ObservedTopology = ObservedTopology.current,
                readiness: @escaping () -> Bool = { true },
                scheduler: TriggerChainScheduling = DispatchTriggerScheduler(),
                restoreEnqueue: @escaping (@escaping @Sendable () -> Void) -> Void = { work in
                    DispatchQueue(label: "winductor.restore", qos: .userInitiated).async(execute: work)
                },
                log: LogWriting? = nil,
                degradeCollector: DegradeCollectingLog? = nil,
                undo: LastRestoreUndo,
                icon: StatusIconControlling,
                notifier: SystemNotifying,
                capabilityLayers: @escaping () -> [CapabilityLayerStatus],
                savePreset: SavePresetFlow,
                openPresetManager: (() -> Void)? = nil,
                openSettings: (() -> Void)? = nil,
                overwritePreset: OverwritePresetFlow? = nil,
                refreshMenu: @escaping () -> Void,
                currentSpaces: @escaping () -> [SpaceEntry]? = { nil },
                popover: RestorePopoverRendering? = nil,
                localization: Localization = L10n.current) {
        self.localization = localization
        self.presetStore = presetStore
        self.topologyProvider = topologyProvider
        self.savePreset = savePreset
        self.openPresetManager = openPresetManager
        self.openSettings = openSettings
        self.overwritePreset = overwritePreset
        self.undo = undo
        self.notifier = notifier
        self.capabilityLayers = capabilityLayers
        self.refreshMenu = refreshMenu
        // Decorate Restore start/completion icons; degradation leaves icon state unchanged.
        let decorated = RestoringIconDecorator(inner: restorer, icon: icon)
        let noticeSink = NoticeSink<RestoreNotice>()
        let outcomeSink = NoticeSink<TriggerOutcome>()
        chain = TriggerChain(presets: presetStore,
                             restorer: decorated,
                             spaces: spaces,
                             topologyProvider: topologyProvider,
                             readiness: readiness,
                             scheduler: scheduler,
                             log: log,
                             degradeCollector: degradeCollector,
                             restoreEnqueue: restoreEnqueue,
                             onNotice: { noticeSink.call($0) },
                             onOutcome: { outcomeSink.call($0) }, localization: localization)
        // Attach callbacks capturing self only after all stored properties are initialized.
        menuWillOpenCarrier.coordinator = self
        noticeSink.set { [weak self] notice in self?.handle(notice: notice) }
        outcomeSink.set { [weak self] outcome in self?.handle(outcome: outcome) }
        popovers = RestorePopoverCoordinator(
            renderer: popover, presets: presetStore, currentSpaces: currentSpaces,
            // Use the same Restore entry point as menus and Main Window, including rejection notices.
            restorePreset: { [weak self] id, key in self?.restorePreset(id: id, topologyKey: key) },
            undo: { [weak undo] in undo?.request() },
            log: log, localization: localization)
    }

    deinit {
        if let observer = screenParamsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Lifecycle

    /// Observe screen parameters, the sole TriggerChain event entry. Unchanged wake/resolution events are filtered by the chain.
    public func start() {
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.screenParametersDidChange()
            }
    }

    /// Stop observation and pending TriggerChain callbacks before app termination.
    public func stop() {
        if let observer = screenParamsObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParamsObserver = nil
        }
        chain.stop()
    }

    // MARK: - Screen events (also callable by unit tests)

    /// Forward events to debounce/stability handling and refresh topology-dependent menu state.
    func screenParametersDidChange() {
        chain.screenParametersChanged()
        refreshMenuOnMain()
    }

    /// Bridge TriggerChain notices to system notifications and menu refresh.
    func handle(notice: RestoreNotice) {
        notifier.deliver(title: notice.title(localization: localization), body: notice.body(localization: localization))
        refreshMenuOnMain()
    }

    /// Bridge outcomes to Restore Prompt/Auto Restore popovers. Automatic Restore uses popovers; manual completion still uses onNotice.
    func handle(outcome: TriggerOutcome) {
        popovers?.handle(outcome: outcome)
        refreshMenuOnMain()
    }

    // MARK: - Full menu supplied to NotReadyGateCoordinator

    /// Build the full menu from current state and availability (spec §6.1).
    public func makeReadyMenu() -> NSMenu {
        let menu = WiredMenuBuilder.build(menuContent(), localization: localization)
        menu.delegate = menuWillOpenCarrier  // Refresh topology, presets, Undo availability, and checkmarks on open.
        return menu
    }

    /// Rebuild items inside the existing NSMenu so an open menu keeps its identity.
    public func refreshItemsInPlace(_ menu: NSMenu) {
        let fresh = WiredMenuBuilder.build(menuContent(), localization: localization)
        menu.removeAllItems()
        // An NSMenuItem cannot belong to two menus; remove it from the temporary menu before inserting it.
        while let item = fresh.items.first {
            fresh.removeItem(item)
            menu.addItem(item)
        }
    }

    /// Use the same Save Current Layout flow as Main Window's topology page.
    public func saveCurrentLayout() {
        savePresetTapped()
    }

    /// Shared manual Restore entry point for menu, Main Window, and prompt. Execute off-main; reject unavailable permissions, changed topology, mirroring, deleted presets, or a busy pipeline with a notification. Nil means accepted.
    @discardableResult
    public func restorePreset(id: String, topologyKey: String) -> ManualRestoreRejection? {
        guard let rejection = chain.restorePresetAsync(id: id, topologyKey: topologyKey) else { return nil }
        notifier.deliver(title: localization.text("rejection.title", table: "Restore"),
                         body: Self.message(for: rejection, localization: localization))
        refreshMenuOnMain()  // Refresh stale action state after rejection.
        return rejection
    }

    /// User-facing explanation for manual Restore rejection.
    static func message(for rejection: ManualRestoreRejection, localization: Localization = L10n.current) -> String {
        switch rejection {
        case .notReady: return localization.text("rejection.notReady", table: "Restore")
        case .topologyChanged: return localization.text("rejection.topologyChanged", table: "Restore")
        case .mirrored: return localization.text("rejection.mirrored", table: "Restore")
        case .presetMissing: return localization.text("rejection.presetMissing", table: "Restore")
        case .restoreInProgress: return localization.text("rejection.restoreInProgress", table: "Restore")
        }
    }

    /// Menu-only snapshot of current content. General does not read it or trigger its capability probe.
    public func menuContent() -> WiredMenuContent {
        let observed = topologyProvider()
        let key = observed.identity.key
        // Mirroring disables the feature globally; do not list presets.
        let record = observed.isMirrored ? nil : presetStore.topology(key: key)
        let presets = record?.presets ?? []
        return WiredMenuContent(
            statusLineTitle: StatusLineState.title(displayCount: observed.displays.count,
                                                   isMirrored: observed.isMirrored,
                                                   presetCount: presets.count,
                                                   autoPresetName: record?.autoPreset?.name, localization: localization),
            canSavePreset: savePreset.availability() == .available,
            restorePresets: presets.map { RestorePresetMenuEntry(id: $0.id, name: $0.name, isAuto: $0.isAuto) },
            canUndo: undo.isAvailable(),
            capabilityTitle: CapabilityStatusLine.title(for: capabilityLayers(), localization: localization),
            onSavePreset: { [weak self] in self?.savePresetTapped() },
            // Bind the topology at menu construction; changed topology at click time is rejected as topology-mismatch.
            onRestorePreset: { [weak self] id in self?.restorePreset(id: id, topologyKey: key) },
            onUndo: { [weak undo] in undo?.request() },
            onManagePresets: openPresetManager,
            canOverwritePreset: overwritePreset?.availability() == .available,
            // Bind overwrite to the original topology and recheck after capture, as Restore does.
            onOverwritePreset: overwritePreset.map { flow in
                { [weak self] id in flow.runAsync(presetID: id, topologyKey: key) { _ in self?.refreshMenuOnMain() } }
            },
            onOpenSettings: openSettings)
    }

    // MARK: - Menu actions routed through WiredMenuBuilder

    private func savePresetTapped() {
        // Capture off-main, prompt on-main, then refresh status and preset menus after saving.
        savePreset.runAsync { [weak self] outcome in
            if case .saved = outcome { self?.refreshMenuOnMain() }
        }
    }

    /// Refresh menus on the main thread even when TriggerChain callbacks arrive on a scheduler queue.
    private func refreshMenuOnMain() {
        let work = { [refreshMenu] in refreshMenu() }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}
