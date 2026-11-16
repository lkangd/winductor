import AppKit
import CoreGraphics
import Darwin
import Foundation
import Localization

// TopologyScreensLive.swift — live topology inputs (public display APIs). Pure logic lives in TopologyIdentity.swift.
// Displays without stable UUIDs do not participate (same Display Ownership rules as snapshot/restore).

extension Displays {
    /// Current active displays → topology input (UUID, name, frame, pixel resolution, rotation, mirrored, built-in).
    public static func topologyScreens(_ infos: [Info] = active()) -> [TopologyScreen] {
        infos.compactMap { info in
            guard let uuid = info.uuid, !uuid.isEmpty else { return nil }
            let mode = CGDisplayCopyDisplayMode(info.id)
            return TopologyScreen(
                uuid: uuid,
                name: localizedName(for: info.id),
                frame: info.bounds,
                pixelWidth: mode?.pixelWidth ?? Int(CGDisplayPixelsWide(info.id)),
                pixelHeight: mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(info.id)),
                rotation: rotation(for: info.id),
                isMirrored: CGDisplayIsInMirrorSet(info.id) != 0,
                isBuiltin: CGDisplayIsBuiltin(info.id) != 0)
        }
    }

    /// Active display info → topology identity (only UUID, frame, rotation; no display-name/resolution reads).
    /// Displays without stable UUIDs do not participate. rotation is injectable (restore engine test stubs).
    public static func topologyIdentity(of infos: [Info],
                                        rotation: (CGDirectDisplayID) -> Int = Displays.rotation(for:)) -> TopologyIdentity {
        TopologyIdentity(screens: infos.compactMap { info in
            guard let uuid = info.uuid, !uuid.isEmpty else { return nil }
            return TopologyScreen(uuid: uuid, name: "", frame: info.bounds, pixelWidth: 0, pixelHeight: 0,
                                  rotation: rotation(info.id), isMirrored: false)
        })
    }

    /// Display name: NSScreen.localizedName (match deviceDescription["NSScreenNumber"] to CGDirectDisplayID);
    /// fall back to dlsym CGDisplayGetName, then "Display <id>" if unavailable (acceptance4 R6 diagnosis:
    /// CGDisplayGetName failed to resolve via dlsym, producing only "Display N", contrary to spec §3.2's default combination of display names).
    /// External display names are preserved verbatim; only the missing-name fallback follows the application language.
    /// nameProvider replaces native name lookup for callers with an existing external name source.
    public static func localizedName(for id: CGDirectDisplayID, localization: Localization = L10n.current,
                                     nameProvider: ((CGDirectDisplayID) -> String?)? = nil) -> String {
        let name: String?
        if let nameProvider {
            name = nameProvider(id)
        } else {
            name = screenName(for: id) ?? displayNameFn(id) as String?
        }
        return name ?? localization.format("display.fallback", table: "Runtime", String(id))
    }

    private static func screenName(for id: CGDirectDisplayID) -> String? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let screen = NSScreen.screens.first { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id }
        return screen.map(\.localizedName).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static let displayNameFn: @convention(c) (UInt32) -> CFString? = {
        for lib in ["/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", ""] {
            let h = lib.isEmpty ? dlopen(nil, RTLD_LAZY) : dlopen(lib, RTLD_LAZY)
            guard let hh = h, let p = dlsym(hh, "CGDisplayGetName") else { continue }
            return unsafeBitCast(p, to: (@convention(c) (UInt32) -> CFString?).self)
        }
        return { _ in nil }
    }()
}

extension ObservedTopology {
    /// Current live topology.
    public static func current() -> ObservedTopology {
        ObservedTopology(screens: Displays.topologyScreens())
    }
}
