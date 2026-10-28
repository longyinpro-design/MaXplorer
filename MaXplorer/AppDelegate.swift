import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var transferQueue: CopyQueueViewModel?
    private var isWaitingForTransfers = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let transferQueue, transferQueue.hasActiveOperations else { return .terminateNow }
        if !isWaitingForTransfers {
            isWaitingForTransfers = true
            Task {
                await transferQueue.cancelAllAndWait()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.applicationIconImage = AppIconFactory.makeIcon()
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        // Runs before any browsing work: a bundle loaded from an ejectable volume
        // dies with SIGBUS when that volume disappears, so offer to relocate first.
        LaunchLocationGuard.presentWarningIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
