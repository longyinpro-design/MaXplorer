import Foundation

extension FileOperationTests {
    static func launchLocationGuardTests() async {
        await test("startup disk needs no relocation") { _ in
            let bundle = URL(fileURLWithPath: "/Applications/MaXplorer.app", isDirectory: true)
            let location = LaunchLocationGuard.location(forBundleAt: bundle) { _ in
                LaunchLocationGuard.VolumeFacts(
                    name: "Macintosh HD",
                    url: URL(fileURLWithPath: "/", isDirectory: true),
                    isRootFileSystem: true,
                    isInternal: true
                )
            }
            try expect(!location.requiresRelocation, "the startup disk was flagged as unsafe")
            try expect(location.volumeName == "Macintosh HD", "volume name was lost")
        }

        await test("external disk needs relocation") { _ in
            let bundle = URL(fileURLWithPath: "/Volumes/yl/build/MaXplorer.app", isDirectory: true)
            let location = LaunchLocationGuard.location(forBundleAt: bundle) { _ in
                LaunchLocationGuard.VolumeFacts(
                    name: "yl",
                    url: URL(fileURLWithPath: "/Volumes/yl", isDirectory: true),
                    isRootFileSystem: false,
                    isInternal: false
                )
            }
            try expect(location.requiresRelocation, "an external disk was treated as safe")
            try expect(location.volumeDescription.contains("外置磁盘"), "external disk was not named as one")
            try expect(location.volumeDescription.contains("yl"), "volume name missing from the description")
        }

        await test("disk image is described without claiming to be internal") { _ in
            let bundle = URL(fileURLWithPath: "/Volumes/MaXplorer 1.11/MaXplorer.app", isDirectory: true)
            let location = LaunchLocationGuard.location(forBundleAt: bundle) { _ in
                LaunchLocationGuard.VolumeFacts(
                    name: "MaXplorer 1.11",
                    url: URL(fileURLWithPath: "/Volumes/MaXplorer 1.11", isDirectory: true),
                    isRootFileSystem: false,
                    isInternal: nil
                )
            }
            try expect(location.requiresRelocation, "a mounted disk image was treated as safe")
            try expect(
                location.volumeDescription.contains("磁盘映像"),
                "disk image was described as an internal disk"
            )
        }

        await test("unknown volume facts err toward staying quiet") { _ in
            let location = LaunchLocationGuard.location(forBundleAt: URL(fileURLWithPath: "/Applications/MaXplorer.app")) { _ in
                nil
            }
            try expect(!location.requiresRelocation, "missing facts produced a launch warning")
            try expect(!location.volumeName.isEmpty, "volume name was empty")
        }

        await test("startup disk facts come from the file system") { _ in
            let root = URL(fileURLWithPath: "/", isDirectory: true)
            guard let facts = LaunchLocationGuard.volumeFacts(for: root) else {
                throw TestFailure.assertion("the root volume reported no resource values")
            }
            try expect(facts.isRootFileSystem, "the root volume did not report itself as the root file system")
            try expect(facts.url != nil, "the root volume reported no volume URL")
        }

        await test("relocation copies the bundle and is idempotent") { dir in
            let source = dir.appendingPathComponent("MaXplorer.app", isDirectory: true)
            let bundleContents = source.appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: bundleContents, withIntermediateDirectories: true)
            try Data("plist".utf8).write(to: bundleContents.appendingPathComponent("Info.plist"))

            let applications = dir.appendingPathComponent("Applications", isDirectory: true)
            try fm.createDirectory(at: applications, withIntermediateDirectories: true)

            let installed = try LaunchLocationGuard.relocate(bundleAt: source, applicationsDirectory: applications)
            try expect(
                installed.standardizedFileURL == applications.appendingPathComponent("MaXplorer.app").standardizedFileURL,
                "relocation installed to \(installed.path)"
            )
            try expect(
                contents(installed.appendingPathComponent("Contents/Info.plist")) == "plist",
                "bundle contents were not copied"
            )

            let again = try LaunchLocationGuard.relocate(bundleAt: source, applicationsDirectory: applications)
            try expect(again.standardizedFileURL == installed.standardizedFileURL, "a second relocation moved the bundle again")
        }
    }
}
