import Foundation

/// Seconds on the recorder's playback clock. No speech or titles are stored.
public enum TakeMarkers {
    public static let name = "keepers-seconds.json"

    public static func read(in folder: URL) throws -> [Double] {
        let file = folder.appendingPathComponent(name)
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        guard try FileManager.default.contentsOfDirectory(atPath: folder.path).contains(name)
        else {
            return []
        }
        let attributes = try file.resourceValues(forKeys: [
            .isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey,
        ])
        guard attributes.isSymbolicLink != true, attributes.isRegularFile == true,
            let size = attributes.fileSize, size <= 131_072
        else { throw CocoaError(.fileReadCorruptFile) }
        let times = try JSONDecoder().decode([Double].self, from: Data(contentsOf: file))
        guard times.count <= 4096, times.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return times
    }

    #if SIRI_PREVIEW && os(macOS) && arch(arm64) && compiler(>=6.4) && canImport(AppIntents, _version: 301.2.12.2)
        public static func mark(in folder: URL, elapsed: TimeInterval) throws {
            var times = try read(in: folder)
            guard elapsed.isFinite, elapsed >= 0, times.count < 4096 else {
                throw CocoaError(.fileWriteUnknown)
            }
            times.append(max(0, elapsed - 3))
            try JSONEncoder().encode(times).write(
                to: folder.appendingPathComponent(name), options: .atomic)
        }
    #endif
}
