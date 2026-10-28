import AppKit
import Foundation

/// Detects — and offers to repair — a launch from a volume that can be ejected.
///
/// A bundle stored outside the startup disk cannot survive its volume leaving.
/// Ejecting a disk, pulling a cable, or unmounting a disk image makes the kernel
/// force-unmount the volume, so the process's own text pages lose their backing
/// vnode. The next instruction fetch then fails in the pager with `SIGBUS`, below
/// the language runtime: no `do`/`catch`, signal handler, or exception guard can
/// intercept it. Crash reports for this app show exactly that shape
/// (`EXC_BAD_ACCESS`, `SIGBUS`, "backing vnode was force unmounted", faulting
/// address inside a read-execute mapped file).
///
/// Relocating the bundle is therefore the only reliable remedy, and the launch
/// check offers to do it instead of pretending the situation is survivable.
enum LaunchLocationGuard {
    /// Where the running bundle actually lives, and whether that location can
    /// disappear underneath the process.
    struct Location: Equatable {
        let bundleURL: URL
        let volumeName: String
        let volumeURL: URL?
        let isStartupDisk: Bool
        /// `nil` when the volume does not report it, as disk images do not.
        let volumeIsInternal: Bool?

        /// True when the bundle has to move before it can be relied on.
        var requiresRelocation: Bool { !isStartupDisk }

        /// Wording that fits both an external disk and a mounted disk image.
        var volumeDescription: String {
            if volumeIsInternal == false { return "外置磁盘「\(volumeName)」" }
            return "磁盘映像或外置卷「\(volumeName)」"
        }
    }

    /// The volume facts the decision needs, split out so tests can state them
    /// without depending on what is mounted on the machine.
    struct VolumeFacts: Equatable {
        let name: String
        let url: URL?
        let isRootFileSystem: Bool
        let isInternal: Bool?
    }

    static let suppressionKey = "SuppressExternalVolumeLaunchWarning"

    /// Test hook: the environment variable keeps automation from waiting on a
    /// modal dialog, and XCTest is recognised so unit tests never present one.
    static var isGuardDisabled: Bool {
        if ProcessInfo.processInfo.environment["MAXPLORER_SKIP_LAUNCH_GUARD"] == "1" { return true }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return true }
        return NSClassFromString("XCTestCase") != nil
    }

    // MARK: - Classification

    /// Classifies the bundle location using injected volume facts.
    static func location(
        forBundleAt bundleURL: URL,
        facts: (URL) -> VolumeFacts? = LaunchLocationGuard.volumeFacts
    ) -> Location {
        let resolved = bundleURL.standardizedFileURL
        let reported = facts(resolved)
        return Location(
            bundleURL: resolved,
            volumeName: reported?.name ?? reported?.url?.lastPathComponent ?? "未知卷",
            volumeURL: reported?.url,
            isStartupDisk: reported?.isRootFileSystem ?? true,
            volumeIsInternal: reported?.isInternal
        )
    }

    /// Reads the volume backing `url` from the file system.
    static func volumeFacts(for url: URL) -> VolumeFacts? {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeURLKey, .volumeIsRootFileSystemKey, .volumeIsInternalKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        return VolumeFacts(
            name: values.volumeName ?? values.volume?.lastPathComponent ?? url.lastPathComponent,
            url: values.volume,
            isRootFileSystem: values.volumeIsRootFileSystem ?? false,
            isInternal: values.volumeIsInternal
        )
    }

    // MARK: - Launch prompt

    /// Presents the relocation prompt once per launch when the bundle sits on a
    /// volume that could be ejected. Returns without touching the UI when the
    /// launch is already safe, when the user suppressed the prompt, or when the
    /// process is an automated test run.
    @MainActor
    static func presentWarningIfNeeded(defaults: UserDefaults = .standard) {
        guard !isGuardDisabled else { return }
        guard !defaults.bool(forKey: suppressionKey) else { return }
        let location = location(forBundleAt: Bundle.main.bundleURL)
        guard location.requiresRelocation else { return }

        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "MaXplorer 正在从\(location.volumeDescription)运行"
        alert.informativeText = """
            \(location.volumeDescription)一旦被拔出或弹出，macOS 会强制卸载该卷，MaXplorer 会立即被系统终止 \
            （SIGBUS，程序自身的代码已不在内存中）。这种终止发生在系统层，程序无法捕获，也无法在退出前保存状态。

            另外，从外置磁盘运行会让 macOS 无法稳定记住磁盘访问授权，因此每次启动都会重新询问权限。

            建议把 MaXplorer 放到「应用程序」文件夹后再使用。
            """
        alert.addButton(withTitle: "移动到「应用程序」")
        alert.addButton(withTitle: "仍然继续")

        let suppression = NSButton(checkboxWithTitle: "以后不再提醒", target: nil, action: nil)
        suppression.state = .off
        alert.accessoryView = suppression
        NSApp.activate(ignoringOtherApps: true)

        let response = alert.runModal()
        if suppression.state == .on {
            defaults.set(true, forKey: suppressionKey)
        }
        guard response == .alertFirstButtonReturn else { return }

        do {
            let installed = try relocate(bundleAt: location.bundleURL)
            NSWorkspace.shared.open(installed)
            NSApp.terminate(nil)
        } catch {
            let failure = NSAlert()
            failure.alertStyle = .warning
            failure.messageText = "无法把 MaXplorer 移到「应用程序」"
            failure.informativeText = error.localizedDescription
            failure.addButton(withTitle: "好")
            failure.runModal()
        }
    }

    // MARK: - Relocation

    enum RelocationError: LocalizedError {
        case copyFailed(String)

        var errorDescription: String? {
            switch self {
            case let .copyFailed(detail):
                return "复制应用包失败：\(detail)"
            }
        }
    }

    /// Copies the bundle to the applications directory and returns the installed
    /// URL. An existing installation is reused rather than overwritten, so the
    /// prompt never destroys a working copy.
    static func relocate(
        bundleAt source: URL,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    ) throws -> URL {
        let fileManager = FileManager.default
        var directory = applicationsDirectory
        if !fileManager.isWritableFile(atPath: directory.path) {
            let fallback = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
            try fileManager.createDirectory(at: fallback, withIntermediateDirectories: true)
            directory = fallback
        }

        let target = directory.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        if fileManager.fileExists(atPath: target.path) { return target }

        try copyBundle(from: source, to: target)
        clearQuarantine(at: target)
        return target
    }

    /// `ditto` preserves resource forks, extended attributes and the embedded
    /// code signature, which a recursive `FileManager` copy does not guarantee.
    private static func copyBundle(from source: URL, to target: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [source.path, target.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            let detail = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw RelocationError.copyFailed(
                detail.flatMap { $0.isEmpty ? nil : $0 } ?? "ditto 退出码 \(process.terminationStatus)"
            )
        }
    }

    /// A copy taken from a disk image inherits its quarantine flag, which makes
    /// Gatekeeper reject the ad-hoc signed bundle on the next launch.
    private static func clearQuarantine(at bundleURL: URL) {
        let attribute = "com.apple.quarantine"
        guard hasQuarantineAttribute(bundleURL, attribute: attribute) else { return }
        removeQuarantineAttribute(at: bundleURL, attribute: attribute)
        guard let enumerator = FileManager.default.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: nil
        ) else { return }
        for case let child as URL in enumerator {
            removeQuarantineAttribute(at: child, attribute: attribute)
        }
    }

    private static func hasQuarantineAttribute(_ url: URL, attribute: String) -> Bool {
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return getxattr(path, attribute, nil, 0, 0, 0) > 0
        }
    }

    private static func removeQuarantineAttribute(at url: URL, attribute: String) {
        _ = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return 0 }
            return removexattr(path, attribute, 0)
        }
    }
}
