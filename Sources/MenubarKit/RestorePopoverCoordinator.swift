import Localization
import Core
import Foundation
import RestoreEngine

// Convert TriggerChain outcomes to prompt/notice content on the calling thread, including live Space reads. Run RestorePopoverState and rendering on the main thread; this coordinator wires actions, Undo, and expiry scheduling.

/// Popover rendering boundary; production anchors to the status item, tests record presentations.
public protocol RestorePopoverRendering: AnyObject {
    /// Renderer reports user actions on the main thread.
    var onEvent: ((RestorePopoverEvent) -> Void)? { get set }
    /// Render on the main thread; hidden dismisses the popover.
    func render(_ presentation: RestorePopoverPresentation)
}

public final class RestorePopoverCoordinator {
    /// Auto Restore notice display duration before expiry (spec §6.3).
    public static let noticeDuration: TimeInterval = 6

    private let localization: Localization
    private let renderer: RestorePopoverRendering?
    private let presets: PresetStore
    private let currentSpaces: () -> [SpaceEntry]?
    private let restorePreset: (_ presetID: String, _ topologyKey: String) -> ManualRestoreRejection?
    private let undo: () -> Void
    private let scheduleAfter: (TimeInterval, @escaping () -> Void) -> Void
    private let log: LogWriting?
    private var state = RestorePopoverState()

    /// currentSpaces supplies shortage data; nil suppresses guidance. restorePreset uses shared admission and returns nil when accepted. undo uses the shared background/two-stage flow. scheduleAfter must invoke expiry callbacks on the main thread.
    public init(renderer: RestorePopoverRendering?,
                presets: PresetStore,
                currentSpaces: @escaping () -> [SpaceEntry]?,
                restorePreset: @escaping (_ presetID: String, _ topologyKey: String) -> ManualRestoreRejection?,
                undo: @escaping () -> Void,
                scheduleAfter: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                },
                log: LogWriting? = nil, localization: Localization = L10n.current) {
        self.localization = localization
        self.renderer = renderer
        self.presets = presets
        self.currentSpaces = currentSpaces
        self.restorePreset = restorePreset
        self.undo = undo
        self.scheduleAfter = scheduleAfter
        self.log = log
        renderer?.onEvent = { [weak self] event in self?.send(event) }
    }

    /// Handle outcomes from any TriggerChain or Restore queue.
    public func handle(outcome: TriggerOutcome) {
        let event: RestorePopoverEvent
        switch outcome {
        case .promptNeeded(let topology):
            event = promptEvent(for: topology)
        case .autoRestored(let restored):
            event = .autoRestored(AutoRestoreNoticeContent.make(restored, localization: localization))
        case .dismissPrompt, .topologyChanging:
            // Immediately dismiss old topology content; a later evaluated outcome replaces it.
            event = .dismiss
        }
        Self.runOnMain { [weak self] in self?.send(event) }
    }

    /// Advance state, render, and execute effects on the main thread.
    func send(_ event: RestorePopoverEvent) {
        let before = state.presentation
        let effects = state.apply(event)
        if state.presentation != before {
            log?.write("[popover] action=render kind=\(Self.kind(of: state.presentation))")
            renderer?.render(state.presentation)
        }
        effects.forEach { perform($0, after: before) }
    }

    /// after is the prior presentation, restored if admission rejects an otherwise valid prompt.
    private func perform(_ effect: RestorePopoverEffect, after previous: RestorePopoverPresentation) {
        switch effect {
        case .restore(let presetID, let topologyKey):
            log?.write("[popover] action=restore preset=\(presetID) topology=\(topologyKey)")
            guard let rejection = restorePreset(presetID, topologyKey) else { return }
            log?.write("[popover] action=restore result=rejected detail=\(rejection)")
            // If busy, reopen the same prompt and selection so the user can retry. Changed topology, mirroring, or deletion invalidates it; the injected caller supplies the rejection notice.
            if rejection == .restoreInProgress, case .prompt(let content) = previous {
                send(.promptNeeded(content))
            }
        case .undo:
            log?.write("[popover] action=undo")
            undo()
        case .openPrompt(let topologyKey):
            guard let topology = presets.topology(key: topologyKey) else { return send(.dismiss) }
            send(promptEvent(for: topology))
        case .scheduleNoticeExpiry(let generation):
            scheduleAfter(Self.noticeDuration) { [weak self] in self?.send(.noticeExpired(generation: generation)) }
        }
    }

    /// Build prompt content from a topology; dismiss if all presets were removed after evaluation.
    private func promptEvent(for topology: PresetTopology) -> RestorePopoverEvent {
        guard let content = RestorePromptContent.make(topology: topology, currentSpaces: currentSpaces(), localization: localization) else {
            return .dismiss
        }
        return .promptNeeded(content)
    }

    private static func kind(of presentation: RestorePopoverPresentation) -> String {
        switch presentation {
        case .hidden: return "hidden"
        case .prompt: return "prompt"
        case .notice: return "notice"
        }
    }

    private static func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}
