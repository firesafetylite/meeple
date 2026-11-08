import XCTest
@testable import MeepleCore

/// Guards the core's platform independence. Each of these broke Swift-on-Linux before it was fixed, so the
/// point isn't tidiness: an unguarded Apple import stops the whole core compiling on another OS.
final class PortabilityTests: XCTestCase {
    private func sourceFiles() throws -> [URL] {
        // The tests run from the package root.
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let dir = root.appendingPathComponent("Sources/MeepleCore")
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
    }

    private func text(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// Apple-only modules may only be imported inside a `#if canImport(...)` guard.
    func testAppleOnlyImportsAreGuarded() throws {
        let appleOnly = ["ImageIO", "Security", "UniformTypeIdentifiers", "AppKit", "SwiftUI", "Combine"]
        for file in try sourceFiles() {
            let lines = text(file).components(separatedBy: "\n")
            var guardDepth = 0
            for (i, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#if") { guardDepth += 1 }
                else if trimmed.hasPrefix("#endif") { guardDepth -= 1 }
                else if trimmed.hasPrefix("import ") {
                    for module in appleOnly where trimmed == "import \(module)" {
                        XCTAssertGreaterThan(guardDepth, 0,
                            "\(file.lastPathComponent):\(i + 1) imports \(module) outside a canImport guard")
                    }
                }
            }
        }
    }

    /// No reactive pipelines: the core publishes through callbacks so it needs nothing beyond Foundation.
    func testNoCombinePipelinesInTheCore() throws {
        for file in try sourceFiles() {
            let body = text(file)
            XCTAssertFalse(body.contains(".sink("), "\(file.lastPathComponent) uses a Combine sink")
            XCTAssertFalse(body.contains("AnyCancellable"), "\(file.lastPathComponent) holds a Combine subscription")
            XCTAssertFalse(body.contains("PassthroughSubject"), "\(file.lastPathComponent) uses a Combine subject")
        }
    }

    /// Image shrinking goes through a protocol, so a platform without ImageIO can substitute its own.
    ///
    /// The passthrough implementation only compiles where ImageIO is absent, so this asserts the seam exists
    /// and that a substitute is honoured — which is the property that makes Linux possible.
    func testImageShrinkingIsPluggable() throws {
        struct Stub: ImageShrinker {
            func prepare(_ input: Data) throws -> (data: Data, mimeType: String, ext: String) {
                (input, "image/png", "png")
            }
        }
        let original = ImageShrinkers.current
        defer { ImageShrinkers.current = original }

        ImageShrinkers.current = Stub()
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let result = try ImageStore.prepare(png)
        XCTAssertEqual(result.mimeType, "image/png", "a substituted shrinker must be used")
        XCTAssertEqual(result.ext, "png")
    }

    /// A file type name comes from the core's own table, not from an Apple API.
    func testFileTypeNamesArePortable() {
        XCTAssertEqual(FileTypeNames.humanName(forExtension: "md"), "Markdown")
        XCTAssertEqual(FileTypeNames.humanName(forExtension: ".PNG"), "PNG image")
        XCTAssertEqual(FileTypeNames.humanName(forExtension: "swift"), "Swift source")
        XCTAssertNil(FileTypeNames.humanName(forExtension: "qqq"))
        XCTAssertNil(FileTypeNames.humanName(forExtension: ""))
    }
}
