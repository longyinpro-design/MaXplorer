import Foundation

/// Decisions for a folder that disappears because the volume holding it did.
///
/// Unplugging a disk makes macOS force-unmount the volume: every path below that
/// mount point stops resolving, and anything still holding a mapped file from it
/// faults in the pager. A window pointed there cannot simply keep refreshing, so it
/// needs deterministic answers to two questions — which volume is gone, and where
/// is a directory that still exists. Both live here, free of AppKit state, so the
/// behaviour can be tested on paths that never touch a real disk.
enum VolumeDisappearanceRecovery {
    /// True when `url` is the volume root itself or anything beneath it.
    static func isInside(_ url: URL, volumeAt volumeURL: URL) -> Bool {
        let target = url.standardizedFileURL.path
        let root = volumeURL.standardizedFileURL.path
        guard root != "/" else { return true }
        return target == root || target.hasPrefix(root + "/")
    }

    /// The first of `volumeURLs` that backed `url`, preferring the deepest match
    /// so a nested mount wins over its host volume.
    static func vanishedVolume(for url: URL, among volumeURLs: some Sequence<URL>) -> URL? {
        volumeURLs
            .filter { isInside(url, volumeAt: $0) }
            .max { $0.standardizedFileURL.path.count < $1.standardizedFileURL.path.count }
    }

    /// The nearest ancestor of `vanishedDirectory` that still exists, or `fallback`
    /// when the only survivors are the mount table itself (`/` and `/Volumes`),
    /// which would leave the user in an empty list rather than somewhere usable.
    static func recoveryDirectory(
        for vanishedDirectory: URL,
        fallback: URL,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        var candidate = vanishedDirectory.standardizedFileURL
        while candidate.path != "/" {
            let parent = candidate.deletingLastPathComponent()
            guard exists(parent) else {
                candidate = parent
                continue
            }
            return isMountTable(parent) ? fallback.standardizedFileURL : parent
        }
        return fallback.standardizedFileURL
    }

    /// `/` and `/Volumes` always exist, even when every volume under them is gone.
    private static func isMountTable(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path == "/" || path == "/Volumes"
    }
}
