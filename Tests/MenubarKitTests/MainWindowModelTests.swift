import Localization
import AppKit
import Core
import Foundation
import SnapshotEngine
import XCTest
@testable import MenubarKit

// MainWindowModel public actions/state and MainWindowController lifecycle (ui-refactor 03). Use real
// temporary storage, injected current topology (count reads), shared undo and external adapters for General
// actions.
final class MainWindowModelTests: XCTestCase {
    private final class NoDialogs: PresetManagerDialogs, PresetOverwriteConfirming {
        func promptRename(currentName: String, message: String?) -> String? { nil }
        func promptAlias(currentAlias: String?, placeholder: String) -> String? { nil }
        func confirmDelete(presetName: String) -> Bool { false }
        func showError(_ message: String) {}
        func confirmOverwrite(presetName: String) -> Bool { false }
    }

    private var directory: URL!
    private var preferenceDomain = ""
    private var store: PresetStore!
    private var clock: Date!
    private var current: ObservedTopology!
    private var topologyReads = 0
    private var canUndo = false
    private var login: TestLoginItem!
    private var generalRefreshes = 0
    private var captureAvailability: LayoutCaptureAvailability = .available
    private var actions: [String] = []
    private var controllers: [MainWindowController] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-mainwindow-\(UUID().uuidString)", isDirectory: true)
        preferenceDomain = "test.winductor.main-model.\(UUID().uuidString)"
        clock = Date(timeIntervalSince1970: 1_794_148_200)
        store = PresetStore(directory: directory, now: { [unowned self] in clock })
        current = office
        topologyReads = 0
        canUndo = false
        login = TestLoginItem()
        generalRefreshes = 0
        captureAvailability = .available
        actions = []
    }

    override func tearDownWithError() throws {
        UserDefaults().removePersistentDomain(forName: preferenceDomain)
        controllers.forEach { $0.window?.close() }
        controllers = []
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Selection

    /// Initially select current topology even without presets. General/About switch pages; another
    /// topology also updates content selection.
    func testSelectionDefaultsToCurrentTopologyAndFollowsClicks() throws {
        try save("家", on: home)
        let model = makeModel()

        XCTAssertEqual(model.state.selection, .topology(office.identity.key), "Select current topology even without presets")
        XCTAssertEqual(model.state.sections.map(\.kind), [.current, .others, .app])

        model.select(.about)
        XCTAssertEqual(model.state.selection, .about)

        model.select(.topology(home.identity.key))
        XCTAssertEqual(model.state.selection, .topology(home.identity.key))
        XCTAssertEqual(model.presets.state.selectedKey, home.identity.key, "Content follows sidebar selection")
    }

    /// Manage Presets always returns to current topology regardless of the previous page.
    func testSelectCurrentTopologyResetsSelection() throws {
        try save("家", on: home)
        let model = makeModel()
        model.select(.topology(home.identity.key))

        model.selectCurrentTopology()
        XCTAssertEqual(model.state.selection, .topology(office.identity.key))
        XCTAssertEqual(model.presets.state.selectedKey, office.identity.key)

        model.select(.general)
        model.selectCurrentTopology()
        XCTAssertEqual(model.state.selection, .topology(office.identity.key))
    }

    /// Reload updates sidebar groups when the current topology changes.
    func testReloadFollowsTopologyChange() throws {
        try save("工作", on: office)
        let model = makeModel()
        current = home

        model.reload()

        XCTAssertEqual(model.state.sections.first?.rows.map(\.page), [.topology(home.identity.key)])
        XCTAssertEqual(model.state.sections[1].rows.map(\.page), [.topology(office.identity.key)])
        XCTAssertEqual(model.state.selection, .topology(home.identity.key))
    }

    // MARK: General page

    /// Permission updates refresh both General and sidebar status dots.
    func testPermissionStatusDrivesDots() {
        let model = makeModel(status: status(ready: true))
        XCTAssertTrue(model.general.screenCaptureGranted)
        XCTAssertFalse(model.state.sections.flatMap(\.rows).contains(where: \.showsStatusDot))

        model.updatePermissionStatus(status(ready: false))

        XCTAssertFalse(model.general.screenCaptureGranted)
        XCTAssertEqual(model.state.sections.flatMap(\.rows).filter(\.showsStatusDot).map(\.page), [.general])
    }

    /// General does not construct menus; undo, login-item and folder actions use their shared modules.
    func testGeneralActionsUseUndoAndPageOwnedDependencies() {
        let model = makeModel()
        XCTAssertFalse(model.general.canUndo)

        model.undoLastRestore()
        XCTAssertEqual(actions, [], "Do not invoke unavailable undo")

        canUndo = true
        login.enabled = true
        model.reload()
        XCTAssertTrue(model.general.canUndo)
        XCTAssertTrue(model.general.loginLaunchChecked)

        model.undoLastRestore()
        model.toggleLoginLaunch()
        model.openPresetsFolder()
        model.openLogsFolder()
        model.openPermissionGuide()
        XCTAssertEqual(actions, ["undo", "login", "presets", "logs", "guide"])
    }

    func testPermissionUpdatesRefreshPresetButtonsWithoutChangingSelection() throws {
        let work = try save("工作", on: office)
        let model = makeModel()
        model.select(.general)
        XCTAssertEqual(model.presets.state.selected?.rows.first?.canRestore, true)
        captureAvailability = .notReady
        model.updatePermissionStatus(status(ready: false))
        XCTAssertEqual(model.state.selection, .general)
        XCTAssertEqual(model.presets.state.selected?.canSavePreset, false)
        XCTAssertEqual(model.presets.state.selected?.rows.first?.id, work.id)
        XCTAssertEqual(model.presets.state.selected?.rows.first?.canRestore, false)
        XCTAssertEqual(model.presets.state.selected?.rows.first?.canOverwrite, false)
        model.presets.savePreset()
        model.presets.restore(presetID: work.id)
        model.presets.overwrite(presetID: work.id)
        XCTAssertTrue(actions.isEmpty)
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets, [work])
        captureAvailability = .available
        model.updatePermissionStatus(status(ready: true))
        XCTAssertEqual(model.state.selection, .general)
        XCTAssertEqual(model.presets.state.selected?.rows.first?.canRestore, true)
        XCTAssertEqual(model.presets.state.selected?.rows.first?.canOverwrite, true)
        XCTAssertEqual(model.presets.state.selected?.canSavePreset, true)
        model.presets.restore(presetID: work.id)
        XCTAssertEqual(actions, ["restore"])
    }

    func testUndoClickRechecksAvailabilityInsteadOfPublishedState() {
        canUndo = true
        let model = makeModel()
        XCTAssertTrue(model.general.canUndo)
        canUndo = false
        model.undoLastRestore()
        XCTAssertTrue(actions.isEmpty, "Silently refuse undo that became unavailable after presentation")
        canUndo = true
        model.undoLastRestore()
        XCTAssertEqual(actions, ["undo"])
    }

    private final class LogSpy: LogWriting, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String] = []
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
        func write(_ line: String) { lock.lock(); recorded.append(line); lock.unlock() }
    }

    private struct LoginFailure: Error, CustomStringConvertible {
        var description: String { "login-failure" }
    }

    func testLoginToggleAndFailureRefreshPageOwnedState() {
        let log = LogSpy()
        let model = makeModel(log: log)
        XCTAssertFalse(model.general.loginLaunchChecked)
        model.toggleLoginLaunch()
        XCTAssertTrue(login.enabled)
        XCTAssertTrue(model.general.loginLaunchChecked)
        model.toggleLoginLaunch()
        XCTAssertFalse(login.enabled)
        XCTAssertFalse(model.general.loginLaunchChecked)
        login.failure = LoginFailure()
        model.toggleLoginLaunch()
        XCTAssertFalse(model.general.loginLaunchChecked, "Failure preserves actual login-item status")
        XCTAssertEqual(generalRefreshes, 3, "Refresh after success and failure")
        XCTAssertEqual(log.lines, ["[login-item] toggle failed error=login-failure"])
    }

    // MARK: Window host

    /// Reuse a single window; closing hides it without releasing it, and reopening retains it.
    func testDockVisibilityFollowsWindowLifetime() throws {
        var visibility: [Bool] = []
        let controller = MainWindowController(model: makeModel(), settleDelay: 2,
                                               setDockVisible: { visibility.append($0) }) { window in
            XCTAssertEqual(visibility.last, true, "Show Dock icon before presentation")
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFront(nil)
        }
        controllers.append(controller)
        controller.show()
        let window = try XCTUnwrap(controller.window)
        window.performClose(nil)
        controller.show()
        XCTAssertEqual(visibility, [true, false, true])
    }

    func testWindowIsSingleInstanceAndCloseHides() throws {
        let controller = makeController()

        controller.show()
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.isVisible)
        controller.show()
        XCTAssertTrue(controller.window === window)

        window.performClose(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isReleasedWhenClosed)

        controller.show()
        XCTAssertTrue(controller.window === window)
        XCTAssertTrue(window.isVisible)
    }

    func testSettingsAlwaysSelectsGeneralAndReusesMainWindowAcrossCloseAndPermissionChanges() throws {
        let controller = makeController()
        controller.showCurrentTopology()
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(controller.model.state.selection, .topology(office.identity.key))
        controller.showGeneral()
        XCTAssertEqual(controller.model.state.selection, .general)
        XCTAssertTrue(controller.window === window)
        controller.model.select(.about)
        controller.showGeneral()
        XCTAssertEqual(controller.model.state.selection, .general)
        controller.model.select(.about)
        window.performClose(nil)
        controller.model.updatePermissionStatus(status(ready: false))
        controller.showGeneral()
        XCTAssertEqual(controller.model.state.selection, .general)
        XCTAssertTrue(controller.window === window)
        XCTAssertFalse(controller.model.general.screenCaptureGranted)
        controller.showCurrentTopology()
        XCTAssertEqual(controller.model.state.selection, .topology(office.identity.key))
        XCTAssertTrue(controller.window === window)
    }

    /// Full-size content, transparent hidden title bar, resizable, minimum approximately 720×520.
    func testWindowChrome() throws {
        let controller = makeController()
        controller.show()
        let window = try XCTUnwrap(controller.window)

        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertGreaterThanOrEqual(window.contentMinSize.width, 720)
        XCTAssertGreaterThanOrEqual(window.contentMinSize.height, 520)
    }

    /// An LSUIElement app has no default Close menu item: the window handles Cmd+W, then retains its instance and page.
    func testCommandWClosesAndReopensSameWindow() throws {
        let controller = makeController()
        controller.show()
        controller.model.select(.about)
        let window = try XCTUnwrap(controller.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertFalse(window.isVisible)
        controller.show()
        XCTAssertTrue(controller.window === window)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(controller.model.state.selection, .about)
    }

    /// Opening reloads; external reloadIfVisible reloads only a visible window.
    func testReloadIfVisibleOnlyWhileVisible() throws {
        let controller = makeController()
        controller.reloadIfVisible()
        let beforeShow = topologyReads

        controller.reloadIfVisible()
        XCTAssertEqual(topologyReads, beforeShow, "Do not reload before opening")

        controller.show()
        XCTAssertEqual(topologyReads, beforeShow + 1, "Reload once on open")
        try save("新", on: office)
        controller.reloadIfVisible()
        XCTAssertEqual(controller.model.presets.state.selected?.rows.map(\.name), ["新"])

        controller.window?.performClose(nil)
        let afterClose = topologyReads
        controller.reloadIfVisible()
        XCTAssertEqual(topologyReads, afterClose, "Do not reload a hidden window")
    }

    /// Opening reloads once even when presentation synchronously makes the window key. Later
    /// reactivation reloads normally (spec §5.1).
    func testOpeningReloadsOnceEvenWhenWindowBecomesKey() throws {
        let controller = makeController(becomesKeyOnPresent: true)
        let before = topologyReads

        controller.show()
        XCTAssertEqual(topologyReads, before + 1, "Reload only once on open")

        let window = try XCTUnwrap(controller.window)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        XCTAssertEqual(topologyReads, before + 2, "Reload on reactivation")

        controller.show()  // Reopen before closing; presentation makes it key again.
        XCTAssertEqual(topologyReads, before + 3, "Reload only once when reopening")
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        XCTAssertEqual(topologyReads, before + 4, "Preserve subsequent activation events")
    }

    /// Screen changes reload a visible window immediately and once more after settleDelay.
    func testScreenParametersChangeReloadsNowAndAfterSettle() throws {
        let controller = makeController(settleDelay: 0.05)
        controller.show()
        let before = topologyReads

        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertEqual(topologyReads, before + 1, "Reload immediately")

        let settled = expectation(description: "settle reload")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(topologyReads, before + 2, "Reload once more after settling")
    }

    // MARK: Traffic lights (ui-refactor 10)

    /// Native controls align with the header's vertical center (25pt below top); close-button left edge
    /// aligns with sidebar row highlights. Preserve placement through resize, AppKit resets, focus
    /// changes and reopen.
    func testTrafficLightsAlignWithHeaderTitleAndSidebarRows() throws {
        XCTAssertEqual(MainWindowMetrics.headerHeight, 50)
        XCTAssertEqual(MainWindowMetrics.sidebarRowInset, 10, "Sidebar row insets are 10pt")
        let controller = makeController()
        controller.show()
        let window = try XCTUnwrap(controller.window)
        assertTrafficLights(in: window, "Opened")

        window.setContentSize(NSSize(width: 1000, height: 720))
        assertTrafficLights(in: window, "Enlarged")
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 740, height: 560)), display: true)
        assertTrafficLights(in: window, "Shrunk")

        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        close.setFrameOrigin(NSPoint(x: 9, y: 9))  // Simulate AppKit restoring the default button position.
        assertTrafficLights(in: window, "After layout reset")

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        assertTrafficLights(in: window, "Reactivated")

        window.performClose(nil)
        controller.show()
        assertTrafficLights(in: window, "Reopened")
    }

    private func assertTrafficLights(in window: NSWindow, _ when: String, file: StaticString = #filePath,
                                     line: UInt = #line) {
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        XCTAssertEqual(buttons.count, 3, file: file, line: line)
        let rects = buttons.map { $0.convert($0.bounds, to: nil) }  // Window coordinates, origin at bottom left.
        for rect in rects {
            XCTAssertEqual(window.frame.height - rect.midY, 25, accuracy: 0.5, "\(when): vertical center below window top", file: file, line: line)
        }
        XCTAssertEqual(rects[0].minX, MainWindowMetrics.sidebarRowInset, accuracy: 0.5, "\(when): close-button left edge",
                       file: file, line: line)
        XCTAssertLessThan(rects[0].maxX, rects[1].minX, "\(when): controls do not overlap", file: file, line: line)
        XCTAssertLessThan(rects[1].maxX, rects[2].minX, "\(when): controls do not overlap", file: file, line: line)
        // Keep every control inside its title-bar container so its entire area is clickable.
        for (button, rect) in zip(buttons, rects) {
            guard let container = button.superview?.superview else { return XCTFail("Missing title-bar container", file: file, line: line) }
            XCTAssertTrue(container.convert(container.bounds, to: nil).contains(rect), "\(when): controls fit inside title-bar container",
                          file: file, line: line)
        }
    }

    // MARK: Helpers

    private func status(ready: Bool) -> PermissionMonitor.Status {
        PermissionMonitor.Status(accessibilityGranted: true, screenCaptureGranted: ready,
                                 screenCaptureNeedsReconfirm: false)
    }

    private func makeModel(status: PermissionMonitor.Status? = nil, log: LogWriting? = nil) -> MainWindowModel {
        let dialogs = NoDialogs()
        let overwrite = OverwritePresetFlow(
            store: store,
            capture: { [unowned self] in LayoutCapture(snapshot: snapshot(), topology: current) },
            availability: { [unowned self] in captureAvailability },
            confirm: dialogs,
            localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")), captureExecutor: { $0() },
            mainExecutor: { $0() })
        let presets = PresetManagerModel(store: store,
                                         topologyProvider: { [unowned self] in topologyReads += 1; return current },
                                         overwrite: overwrite,
                                         restore: { [unowned self] _, _ in actions.append("restore") },
                                         save: { [unowned self] in actions.append("save") },
                                         dialogs: dialogs, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        let performer = TestUndoPerformer()
        performer.availability = { [unowned self] in canUndo }
        performer.onUndo = { [unowned self] in actions.append("undo") }
        let undo = LastRestoreUndo(performer: performer, readiness: { true }, enqueue: { $0() },
                                   notifier: TestNotificationRecorder(), refresh: {})
        login.onToggle = { [unowned self] in actions.append("login") }
        return MainWindowModel(presets: presets,
                               permissionStatus: status ?? self.status(ready: true),
                               undo: undo, loginItem: login,
                               openPermissionGuide: { [unowned self] in actions.append("guide") },
                               presetsFolder: directory,
                               logsFolder: directory.appendingPathComponent("logs"),
                               openFolder: { [unowned self] folder in
                                   if folder == directory { actions.append("presets") }
                                   else {
                                       XCTAssertEqual(folder, directory.appendingPathComponent("logs"))
                                       actions.append("logs")
                                   }
                               },
                               refreshPresentations: { [unowned self] in generalRefreshes += 1 },
                               log: log,
                               version: "9.9.9", localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")),
                               languageSettings: LanguageSettings(store: LanguagePreferenceStore(defaults: UserDefaults(suiteName: preferenceDomain)!), startupPreference: .system))
    }

    /// - Parameter becomesKeyOnPresent: Simulate presentation synchronously sending windowDidBecomeKey.
    private func makeController(settleDelay: TimeInterval = 2, becomesKeyOnPresent: Bool = false) -> MainWindowController {
        // Present off-screen without activating this process or flashing test windows.
        let controller = MainWindowController(model: makeModel(), settleDelay: settleDelay) { window in
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFront(nil)
            if becomesKeyOnPresent {
                (window.delegate as? MainWindowController)?
                    .windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            }
        }
        controllers.append(controller)
        return controller
    }

    @discardableResult
    private func save(_ name: String, on topology: ObservedTopology) throws -> Preset {
        defer { clock = clock.addingTimeInterval(60) }
        return try store.addPreset(name: name, snapshot: snapshot(), topology: topology)
    }

    private func snapshot() -> Snapshot {
        Snapshot(capturedAt: clock, topology: [], spaces: [], windows: [])
    }

    private func topology(_ screens: [(String, String, CGFloat)]) -> ObservedTopology {
        ObservedTopology(screens: screens.map { uuid, name, x in
            TopologyScreen(uuid: uuid, name: name, frame: CGRect(x: x, y: 0, width: 1512, height: 982),
                           pixelWidth: 3024, pixelHeight: 1964, rotation: 0, isMirrored: false)
        })
    }

    private var home: ObservedTopology { topology([("BUILTIN", "内置", 0), ("DELL-1", "DELL U2723QE", 1512)]) }
    private var office: ObservedTopology { topology([("BUILTIN", "内置", 0), ("LG-1", "LG HDR 4K", 1512)]) }
}
