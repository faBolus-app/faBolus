import Foundation
import SnapshotTesting
import Testing
import UIKit

/// Compares a screen with its reference image, which is recorded at iOS 27 (scripts/test-ios.sh).
///
/// An earlier iOS draws the system's controls differently, so there each screen is only drawn, to show that it can
/// be: a crash, a time-out or an empty image still fails. Nothing is written beside the references, which a run
/// that finds one missing would otherwise fill in with the wrong system's image.
@MainActor
func checkSnapshot<Value>(
    of value: @autoclosure () throws -> Value, as strategy: Snapshotting<Value, UIImage>, named name: String,
    fileID: StaticString, file: StaticString, testName: String, line: UInt, column: UInt
) {
    guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion < referenceSystemMajorVersion else {
        assertSnapshot(
            of: try value(), as: strategy, named: name, fileID: fileID, file: file, testName: testName, line: line,
            column: column)
        return
    }
    let location = SourceLocation(
        fileID: "\(fileID)", filePath: "\(file)", line: Int(line), column: Int(column))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("drawn-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    // Recording answers with a message whether or not it drew: the image it wrote is what says it did.
    let message = verifySnapshot(
        of: try value(), as: strategy, named: name, record: .all, snapshotDirectory: directory.path, fileID: fileID,
        file: file, testName: testName, line: line, column: column)
    let written = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    let image = written.first.flatMap { UIImage(contentsOfFile: $0.path) }
    #expect(
        image.map { $0.size.width > 0 && $0.size.height > 0 } == true,
        "\(name) wasn't drawn: \(message ?? "no image")", sourceLocation: location)
}

/// The iOS the reference images are recorded on.
private let referenceSystemMajorVersion = 27
