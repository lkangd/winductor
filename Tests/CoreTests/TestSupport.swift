import Foundation
import XCTest

// TestSupport — shared CoreTests helpers: isolated temporary directory (one per case, cleaned up afterward).
enum TestSupport {
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-coretests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
extension XCTestCase {
    func makeTempDir() throws -> URL { try TestSupport.makeTempDir() }
}
