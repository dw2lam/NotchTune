import Foundation

/// A preferences domain for a test, kept in the temporary folder. A plain
/// name would leave a file in ~/Library/Preferences for every run, even once
/// the domain is removed.
func scratchSuite(_ name: String) -> String {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notchtune-tests", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appendingPathComponent(name).path
}
