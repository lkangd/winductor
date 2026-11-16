import UniformTypeIdentifiers

/// 自有拖放类型：不能把其他应用的文本或其他预设的应用行当作移动请求。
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
