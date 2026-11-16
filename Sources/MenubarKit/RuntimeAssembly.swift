import AppKit
import Core
import Foundation
import RestoreEngine
import SnapshotEngine
import SpaceAdapter

// Production assembly: Not Ready gate, restore stack, and SavePresetFlow (display-presets 03).
// OverwritePresetFlow covers display-presets 07; MainWindowController covers ui-refactor 03.
// The app entry target depends on MenubarKit instead of directly importing SnapshotEngine, RestoreEngine,
// or SpaceAdapter, so production assembly is centralized here.
// SpaceAdapter supplies probes and Space ownership to the restore engine, trigger chain, and capture flow.
// MenuRestoreCoordinator wires the full menu (spec §6.1); NotReadyGateCoordinator selects it when ready,
// or the placeholder and passive reconfirmation guidance while Not Ready (spec §8.4).
// One degrade-collecting sink supplies both completion-notification notes and capability status (spec §8.5).

public enum RuntimeAssembly {
    /// Assemble the app and return its readiness-gate and menu coordinators.
    /// Start gate first for the initial permission/menu decision, then the menu's screen observer.
    /// - Parameters:
    /// - statusItem: StatusPresenting owns the readiness badge; StatusIconControlling owns idle/restoring icons.
    /// - notifier: SystemNotifying seam; production uses UserNotificationPoster instead of directly testing UNUserNotificationCenter.
    /// - popoverAnchor: Status button in production; nil suppresses restore and automatic-restore popovers.
    /// - appLog: Structured sink, defaulting to FileLogSink's app.log in the log directory.
    /// Tests inject an in-memory sink.
    public static func assembleAppRoot(
        monitor: PermissionMonitor,
        statusItem: StatusPresenting & StatusIconControlling,
        notifier: SystemNotifying,
        loginItem: LoginItemServicing = SMAppServiceLoginItem(),
        storeDirectory: URL = PresetStore.defaultDirectory,
        popoverAnchor: (() -> NSView?)? = nil,
        appLog: LogWriting? = nil
    ) -> (gateCoordinator: NotReadyGateCoordinator, menuCoordinator: MenuRestoreCoordinator) {
        let sink = appLog ?? FileLogSink(directory: SnapshotStore.defaultLogDirectory, fileName: "app.log")
        let collector = DegradeCollectingLog(inner: sink)
        let adapter = SpaceAdapter(log: collector)
        // Share one preset store across undo, trigger decisions, menus, and capture.
        let presetStore = PresetStore(directory: storeDirectory, log: collector)
        // Restore and Undo exclusively own SkyLight; capture and pending geometry yield during those pipelines.
        // Concurrent SLS reads reproduced managedSpaces failure and a silent full L2 skip in production on 11-03.
        let session = SkyLightSession(log: collector)
        // One module records deferred geometry, overlays snapshots, and applies it when visible; its polling follows the app lifetime.
        let bridge = SpaceAdapterBridge(adapter)
        let deferredGeometry = DeferredGeometry(directory: storeDirectory, spaces: bridge,
                                                session: session, log: collector)
        let restoreEngine = RestoreEngine(store: presetStore,
                                          spaces: bridge,
                                          session: session,
                                          deferredGeometry: deferredGeometry,
                                          log: collector)
        deferredGeometry.start()
        let capabilityProbe = SpaceAdapterCapabilityProbe(adapter: adapter)
        // Save New Preset captures once using the shared exclusive session and deferred-geometry overlay.
        let savePreset = makeSavePresetFlow(gatedBy: monitor, store: presetStore, spaces: adapter, session: session,
                                            deferredGeometry: deferredGeometry, notifier: notifier, log: collector)
        // Main Window and Save Preset submenu share one overwrite flow with the same availability as save.
        let overwritePreset = makeOverwritePresetFlow(availability: { savePreset.availability() }, store: presetStore,
                                                      spaces: adapter, session: session,
                                                      deferredGeometry: deferredGeometry, notifier: notifier, log: collector)
        // Construct Undo before all presentation entry points; refresh only through weak targets to avoid ownership cycles.
        let coordinatorBox = WeakCoordinatorBox()
        let undo = LastRestoreUndo(performer: restoreEngine,
                                   readiness: { monitor.status.isReady },
                                   notifier: notifier,
                                   refresh: { coordinatorBox.refreshPresentations() })
        // Preset restore/save use the menu coordinator; General uses shared Undo and its dedicated actions directly.
        let presetManager = PresetManagerModel(
            store: presetStore,
            overwrite: overwritePreset,
            restore: { id, key in coordinatorBox.coordinator?.restorePreset(id: id, topologyKey: key) },
            // Save Current Layout on the topology page shares the menu capture flow and refreshes the window afterward.
            save: { coordinatorBox.coordinator?.saveCurrentLayout() },
            dialogs: AlertPresetManagerDialogs(),
            // Preset Space-shortage comparison shares the restore prompt reader; yield to exclusive pipelines and omit hints on read failure.
            currentSpaces: { session.shared { session.slsRead { try? adapter.managedSpaces() } } ?? nil },
            appName: ApplicationNames.localizedName(bundleID:))
        let mainWindow = MainWindowController(model: MainWindowModel(
            presets: presetManager,
            permissionStatus: monitor.status,
            undo: undo,
            loginItem: loginItem,
            openPermissionGuide: { coordinatorBox.gate?.showPermissionGuide() },
            presetsFolder: storeDirectory,
            logsFolder: SnapshotStore.defaultLogDirectory,
            refreshPresentations: { coordinatorBox.refreshPresentations() },
            log: collector))
        coordinatorBox.mainWindow = mainWindow
        // General permission status dots track monitor updates on the main thread.
        monitor.addStatusObserver { [weak mainWindow] status in mainWindow?.model.updatePermissionStatus(status) }

        let menuCoordinator = MenuRestoreCoordinator(
            presetStore: presetStore,
            restorer: restoreEngine,
            spaces: ManagedSpaceListProvider(adapter),
            readiness: { [monitor] in monitor.status.isReady },
            scheduler: DispatchTriggerScheduler(),
            log: collector,
            degradeCollector: collector,
            undo: undo,
            icon: statusItem,
            notifier: notifier,
            capabilityLayers: { capabilityProbe.probe() },
            savePreset: savePreset,
            openPresetManager: { mainWindow.showCurrentTopology() },
            openSettings: { mainWindow.showGeneral() },
            overwritePreset: overwritePreset,
            // Restore/save/undo completion and login-item changes also refresh the visible Main Window.
            refreshMenu: { coordinatorBox.refreshPresentations() },
            // Space-shortage comparison yields to restore/undo's exclusive SkyLight ownership; unavailable reads suppress the hint.
            currentSpaces: { session.shared { session.slsRead { try? adapter.managedSpaces() } } ?? nil },
            popover: popoverAnchor.map { StatusItemPopoverPresenter(anchor: $0) })
        coordinatorBox.coordinator = menuCoordinator
        let gateCoordinator = NotReadyGateCoordinator(
            monitor: monitor,
            statusItem: statusItem,
            makeReadyMenu: { menuCoordinator.makeReadyMenu() },
            onOpenSettings: { mainWindow.showGeneral() })
        coordinatorBox.gate = gateCoordinator
        return (gateCoordinator, menuCoordinator)
    }
}

/// Filled during assembly, read during runtime on the main thread; weak targets let Undo and Main Window safely retain refresh callbacks.
/// Menu opening callbacks retain the Main Window explicitly, without relying on refresh closures for ownership.
final class WeakCoordinatorBox {
    weak var coordinator: MenuRestoreCoordinator?
    weak var gate: NotReadyGateCoordinator?
    weak var mainWindow: MainWindowController?

    func refreshPresentations() {
        gate?.refreshMenuNow()
        mainWindow?.reloadIfVisible()
    }
}
