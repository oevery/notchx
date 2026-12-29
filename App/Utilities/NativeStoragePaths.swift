import Foundation

/// Historic directory migration copies data without invalidating old file URLs.
/// Shelf resolves its persisted references directly, without migrating directories.
enum NativeStoragePaths {
    static func directory(in root: URL, component: String) -> URL {
        let manager = FileManager.default
        let destination = root.appendingPathComponent("NotchX", isDirectory: true)
            .appendingPathComponent(component, isDirectory: true)
        let legacy = root.appendingPathComponent("SuperIsland", isDirectory: true)
            .appendingPathComponent(component, isDirectory: true)
        func isDirectory(_ url: URL) -> Bool {
            var directory: ObjCBool = false
            return manager.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
        }
        if isDirectory(legacy) {
            if manager.fileExists(atPath: destination.path) {
                return isDirectory(destination) ? destination : legacy
            }
            let staging = destination.deletingLastPathComponent()
                .appendingPathComponent(".migration-" + UUID().uuidString, isDirectory: true)
            do {
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: legacy, to: staging)
                try manager.moveItem(at: staging, to: destination)
                return destination
            } catch {
                try? manager.removeItem(at: staging)
                // A concurrent migration may have published a complete directory first.
                return isDirectory(destination) ? destination : legacy
            }
        }
        try? manager.createDirectory(at: destination, withIntermediateDirectories: true)
        return destination
    }
}
