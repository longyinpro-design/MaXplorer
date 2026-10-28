import Foundation

extension FileOperationTests {
    static func volumeDisappearanceTests() async {
        await test("volume containment keeps siblings apart") { _ in
            let root = URL(fileURLWithPath: "/Volumes/yl", isDirectory: true)
            try expect(
                VolumeDisappearanceRecovery.isInside(root, volumeAt: root),
                "volume root is not inside itself"
            )
            try expect(
                VolumeDisappearanceRecovery.isInside(
                    URL(fileURLWithPath: "/Volumes/yl/AgentData/build", isDirectory: true),
                    volumeAt: root
                ),
                "descendant was not recognised"
            )
            try expect(
                !VolumeDisappearanceRecovery.isInside(
                    URL(fileURLWithPath: "/Volumes/yl2/AgentData", isDirectory: true),
                    volumeAt: root
                ),
                "a name sharing the prefix was treated as inside the volume"
            )
            try expect(
                !VolumeDisappearanceRecovery.isInside(
                    URL(fileURLWithPath: "/Users/long/Code", isDirectory: true),
                    volumeAt: root
                ),
                "an unrelated path was treated as inside the volume"
            )
        }

        await test("startup disk owns every path") { _ in
            let startup = URL(fileURLWithPath: "/", isDirectory: true)
            for path in ["/Applications/MaXplorer.app", "/Users/long", "/Volumes/not-mounted"] {
                try expect(
                    VolumeDisappearanceRecovery.isInside(URL(fileURLWithPath: path), volumeAt: startup),
                    "\(path) was not attributed to the startup disk"
                )
            }
        }

        await test("unmounted volume is the deepest match") { _ in
            let host = URL(fileURLWithPath: "/Volumes/yl", isDirectory: true)
            let nested = URL(fileURLWithPath: "/Volumes/yl/nested", isDirectory: true)
            let target = URL(fileURLWithPath: "/Volumes/yl/nested/file.txt", isDirectory: false)
            try expect(
                VolumeDisappearanceRecovery.vanishedVolume(for: target, among: [host, nested]) == nested,
                "the nested mount did not win"
            )
            try expect(
                VolumeDisappearanceRecovery.vanishedVolume(
                    for: URL(fileURLWithPath: "/Users/long/file.txt"),
                    among: [host, nested]
                ) == nil,
                "a path outside every volume matched one"
            )
        }

        await test("recovery walks to the nearest surviving ancestor") { _ in
            let vanished = URL(fileURLWithPath: "/Volumes/yl/AgentData/build/run", isDirectory: true)
            let survivor = URL(fileURLWithPath: "/Volumes/yl/AgentData", isDirectory: true)
            let destination = VolumeDisappearanceRecovery.recoveryDirectory(
                for: vanished,
                fallback: URL(fileURLWithPath: "/Users/long", isDirectory: true)
            ) { $0.standardizedFileURL == survivor }
            try expect(destination == survivor, "recovery picked \(destination.path) instead of the survivor")
        }

        await test("recovery falls back to home rather than the mount table") { _ in
            let vanished = URL(fileURLWithPath: "/Volumes/yl/AgentData/build/run", isDirectory: true)
            let mountTable: Set<String> = ["/", "/Volumes"]
            let destination = VolumeDisappearanceRecovery.recoveryDirectory(
                for: vanished,
                fallback: URL(fileURLWithPath: "/Users/long", isDirectory: true)
            ) { mountTable.contains($0.standardizedFileURL.path) }
            try expect(
                destination.path == "/Users/long",
                "an empty mount table was offered instead of a usable directory (\(destination.path))"
            )
        }
    }
}
