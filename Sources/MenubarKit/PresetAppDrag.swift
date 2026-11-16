import Localization
import UniformTypeIdentifiers

/// Private drag payload: text from other apps and rows from other presets cannot become move requests.
struct PresetAppDrag: Codable, Equatable {
    let sessionID: String
    let topologyKey: String
    let presetID: String
    let displayUUID: String
    let spaceIndex: Int
    let bundleID: String
}

extension UTType {
    static let winductorPresetApp = UTType(exportedAs: "app.winductor.preset-app")
}
