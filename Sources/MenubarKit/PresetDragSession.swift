import Localization
import AppKit
import Core
import SwiftUI
import UniformTypeIdentifiers

/// Drag previews are separate from preset drafts: hovering previews; dropping calls moveApp.
final class PresetDragSession: ObservableObject {
    struct Target: Equatable {
        let displayUUID: String
        let spaceIndex: Int
    }

    @Published private(set) var item: PresetAppDrag?
    @Published private(set) var app: PresetDetailApp?
    @Published private(set) var target: Target?
    @Published private(set) var preview: PresetDetail?

    func begin(item: PresetAppDrag, app: PresetDetailApp) {
        self.item = item
        self.app = app
        target = nil
        preview = nil
    }

    func accepts(_ target: Target, isFullscreen: Bool) -> Bool {
        guard let item else { return false }
        return !isFullscreen && item.displayUUID == target.displayUUID
    }

    func enter(_ target: Target, isFullscreen: Bool, preview: PresetDetail? = nil) {
        let accepted = accepts(target, isFullscreen: isFullscreen) ? target : nil
        guard self.target != accepted || self.preview != preview else { return }
        self.preview = accepted == nil ? nil : preview
        self.target = accepted
    }

    func leave(_ target: Target) {
        if self.target == target {
            self.target = nil
            preview = nil
        }
    }

    func end() {
        target = nil
        item = nil
        app = nil
        preview = nil
    }
}

/// Native draggingSession completion clears previews after cancellation, leaving the window or invalid
/// drops. The transparent overlay handles dragging only; SwiftUI draws app rows and exposes accessibility.
struct PresetAppDragSource: NSViewRepresentable {
    let item: PresetAppDrag
    let app: PresetDetailApp
    let session: PresetDragSession
    let animation: Animation?

    func makeNSView(context: Context) -> DragSourceView { DragSourceView() }

    func updateNSView(_ view: DragSourceView, context: Context) {
        view.item = item
        view.app = app
        view.onBegin = { withAnimation(animation) { session.begin(item: item, app: app) } }
        view.onEnd = { withAnimation(animation) { session.end() } }
    }

    final class DragSourceView: NSView, NSDraggingSource {
        var item: PresetAppDrag?
        var app: PresetDetailApp?
        var onBegin: (() -> Void)?
        var onEnd: (() -> Void)?
        private var mouseDownPoint: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = convert(event.locationInWindow, from: nil)
        }

        override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let start = mouseDownPoint, hypot(point.x - start.x, point.y - start.y) >= 4,
                  let item, let app, let data = try? JSONEncoder().encode(item) else { return }
            mouseDownPoint = nil
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setData(data, forType: NSPasteboard.PasteboardType(UTType.winductorPresetApp.identifier))
            let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
            let image = Self.preview(app: app, width: min(max(bounds.width, 140), 280))
            draggingItem.setDraggingFrame(NSRect(x: point.x - 20, y: point.y - image.size.height / 2,
                                                  width: image.size.width, height: image.size.height), contents: image)
            onBegin?()
            let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            onEnd?()
        }

        private static func preview(app: PresetDetailApp, width: CGFloat) -> NSImage {
            NSImage(size: NSSize(width: width, height: 34), flipped: false) { rect in
                let card = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
                NSColor.controlBackgroundColor.setFill()
                card.fill()
                NSColor.controlAccentColor.withAlphaComponent(0.5).setStroke()
                card.stroke()
                ApplicationIcons.icon(bundleID: app.bundleID).draw(in: NSRect(x: 9, y: 9, width: 16, height: 16))
                let title = app.name + (app.windowCountText.map { " \($0)" } ?? "")
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingTail
                (title as NSString).draw(in: NSRect(x: 32, y: 9, width: width - 40, height: 17), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
                ])
                return true
            }
        }
    }
}

/// SwiftUI reports desktop geometry; the native target spans the display card and survives app-row movement.
struct PresetDropRegion: Equatable {
    let target: PresetDragSession.Target
    let frame: CGRect
    let isFullscreen: Bool
}

struct PresetDisplayDropTarget: NSViewRepresentable {
    let session: PresetDragSession
    let displayUUID: String
    let regions: [PresetDropRegion]
    let model: PresetManagerModel
    let presetID: String
    let animation: Animation?

    func makeNSView(context: Context) -> DropTargetView { DropTargetView() }

    func updateNSView(_ view: DropTargetView, context: Context) {
        view.session = session
        view.regions = regions
        view.validate = { payload, target in
            payload == session.item && payload.sessionID == model.dragSessionID
                && payload.topologyKey == model.state.selectedKey && payload.presetID == presetID
                && target.displayUUID == displayUUID
                && regions.contains { $0.target == target && !$0.isFullscreen }
                && session.accepts(target, isFullscreen: false)
        }
        view.onEnter = { target in
            guard session.target != target, let item = session.item else { return }
            // Returning to the source desktop previews the current layout; it does not invoke a
            // transformation requiring a different Space.
            let preview = item.spaceIndex == target.spaceIndex
                ? model.detail(presetID: presetID)
                : model.previewDetail(for: item, toDisplay: target.displayUUID,
                                      spaceIndex: target.spaceIndex, presetID: presetID)
            guard let preview else { return }
            withAnimation(animation) { session.enter(target, isFullscreen: false, preview: preview) }
        }
        view.onExit = {
            if let target = session.target, target.displayUUID == displayUUID {
                withAnimation(animation) { session.leave(target) }
            }
        }
        view.onDrop = { payload, target in
            withAnimation(animation) {
                if payload.spaceIndex == target.spaceIndex {
                    session.end()
                    return true
                }
                let moved = model.moveApp(payload, toDisplay: target.displayUUID,
                                          spaceIndex: target.spaceIndex, presetID: presetID)
                session.end()
                return moved
            }
        }
    }

    final class DropTargetView: NSView {
        weak var session: PresetDragSession?
        var regions: [PresetDropRegion] = []
        var validate: ((PresetAppDrag, PresetDragSession.Target) -> Bool)?
        var onEnter: ((PresetDragSession.Target) -> Void)?
        var onExit: (() -> Void)?
        var onDrop: ((PresetAppDrag, PresetDragSession.Target) -> Bool)?
        private var lastLocation: NSPoint?
        private var lastTarget: PresetDragSession.Target?
        private static let pasteboardType = NSPasteboard.PasteboardType(UTType.winductorPresetApp.identifier)

        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([Self.pasteboardType])
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? {
            session?.item == nil ? nil : super.hitTest(point)
        }

        /// Span the card horizontally. Assign gaps and bottom padding to the nearest desktop,
        /// including fullscreen regions so they cannot be mistaken for user desktops or another
        /// display.
        private func nearestTarget(at point: NSPoint) -> PresetDragSession.Target? {
            guard bounds.contains(point) else { return nil }
            func distance(_ region: PresetDropRegion) -> CGFloat {
                max(region.frame.minY - point.y, point.y - region.frame.maxY, 0)
            }
            return regions.min { distance($0) < distance($1) }?.target
        }

        private func destination(_ sender: NSDraggingInfo) -> (PresetAppDrag, PresetDragSession.Target)? {
            guard sender.draggingSourceOperationMask.contains(.move),
                  let data = sender.draggingPasteboard.data(forType: Self.pasteboardType),
                  let item = try? JSONDecoder().decode(PresetAppDrag.self, from: data) else { return nil }
            let location = sender.draggingLocation
            // When the pointer is stationary, layout animation must not move the selected desktop out from under it.
            let target = lastLocation == location ? lastTarget : nearestTarget(at: convert(location, from: nil))
            guard let target, validate?(item, target) == true else { return nil }
            return (item, target)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            resetTracking()
            return draggingUpdated(sender)
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let (_, target) = destination(sender) else {
                resetTracking()
                onExit?()
                return []
            }
            lastLocation = sender.draggingLocation
            lastTarget = target
            onEnter?(target)
            return .move
        }
        override func draggingExited(_ sender: NSDraggingInfo?) {
            resetTracking()
            onExit?()
        }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { destination(sender) != nil }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let (item, target) = destination(sender) else { return false }
            resetTracking()
            return onDrop?(item, target) ?? false
        }
        private func resetTracking() {
            lastLocation = nil
            lastTarget = nil
        }
    }
}
