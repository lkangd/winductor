import Localization
import AppKit
import Core
import SwiftUI
import Vision
import XCTest
@testable import MenubarKit

final class ArrangementLabelsTests: XCTestCase {
    @MainActor
    func testThreeDisplayDiagramShowsEveryResolution() throws {
        let displays = [
            TopologyDisplayInfo(uuid: "left", name: "DELL Left", frame: .init(x: 0, y: 0, w: 1920, h: 1080),
                                pixelWidth: 1920, pixelHeight: 1080, rotation: 0),
            TopologyDisplayInfo(uuid: "middle", name: "DELL Middle", frame: .init(x: 1920, y: 0, w: 1920, h: 1080),
                                pixelWidth: 2560, pixelHeight: 1440, rotation: 0),
            TopologyDisplayInfo(uuid: "right", name: "LG Portrait", frame: .init(x: 3840, y: 0, w: 1440, h: 2560),
                                pixelWidth: 1440, pixelHeight: 2560, rotation: 90),
        ]
        var state = PresetManagerState.empty
        state.presentation = PresetLocalization(Localization(language: .english, region: Locale(identifier: "en_US")))
        let renderer = ImageRenderer(content: ArrangementDiagram(state: state, displays: displays,
                                                                 isDimmed: false, onSelect: { _ in })
            .frame(width: 576).background(Color.white).environment(\.colorScheme, .light))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        let compact = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "x", with: "×").replacingOccurrences(of: ",", with: "")
        for resolution in ["1920×1080", "2560×1440", "1440×2560"] {
            XCTAssertTrue(compact.contains(resolution), "Missing \(resolution): \(text)")
        }
        for name in ["DELLLeft", "DELLMiddle", "LGPortrait"] {
            XCTAssertTrue(compact.contains(name), "Missing full name \(name): \(text)")
        }
        if let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] {
            let bitmap = NSBitmapImageRep(cgImage: image)
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                URL(fileURLWithPath: dir).appendingPathComponent("three-display-labels.png"))
        }
    }
}
