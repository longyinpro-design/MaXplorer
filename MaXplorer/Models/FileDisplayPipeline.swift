import Foundation

/// Shared by folder filtering and recursive results; metadata is already loaded.
nonisolated enum FileDisplayPipeline {
    static func displayedItems(
        from items: [FileItem], descriptor: FileSortDescriptor, query: String, showAliases: Bool
    ) -> [FileItem] {
        let filtered: [FileItem]
        if query.isEmpty && showAliases {
            filtered = items
        } else {
            filtered = items.filter { item in
                (showAliases || !item.isAlias)
                    && (query.isEmpty || SearchMatchMode.contains.matches(item.name, query: query))
            }
        }
        return FileSorter.sorted(filtered, by: descriptor)
    }
}

/// File-system reads and presentation preparation share a background task, so a
/// busy SwiftUI layout cannot delay the sort between those two stages.
struct FileDisplayOptions: Equatable, Sendable {
    let descriptor: FileSortDescriptor
    let query: String
    let showAliases: Bool
    let grouping: FileGroupingMode

    @concurrent func arrange(_ items: [FileItem]) async -> (sections: [FilePresentationSection], rows: [FileItem]) {
        let sorted = FileDisplayPipeline.displayedItems(
            from: items, descriptor: descriptor, query: query, showAliases: showAliases
        )
        let sections = FileBrowserPresentation.sections(from: sorted, grouping: grouping)
        return (sections, FileBrowserPresentation.flattenedItems(in: sections))
    }
}

/// Fast directories publish once. Slow reads still show accumulated rows while
/// metadata is arriving, without asking the main actor to buffer every batch.
actor DirectoryListingProgress {
    private var items: [FileItem] = []
    private var nextDisplay = ContinuousClock.now.advanced(by: .milliseconds(50))

    func append(_ batch: [FileItem]) -> [FileItem]? {
        items.append(contentsOf: batch)
        let now = ContinuousClock.now
        guard now >= nextDisplay else { return nil }
        nextDisplay = now.advanced(by: .milliseconds(200))
        return items
    }
}
