import Foundation
import Observation
import SulaKit

/// State of the batch-rename mode: the picked files, the methods, and a live preview.
@MainActor @Observable
final class BatchModel {
    enum ActionKind: String, CaseIterable {
        case rename
        case move
        case copy

        var title: String {
            switch self {
            case .rename: "改名"
            case .move: "移动"
            case .copy: "复制"
            }
        }
    }

    var items: [RenameItem] = [] { didSet { refresh() } }
    var methods: [RenameMethod] = [] { didSet { refresh() } }
    var actionKind = ActionKind.rename { didSet { refresh() } }
    var destination: URL? { didSet { refresh() } }
    private(set) var previews: [RenamePreview] = []
    private(set) var errors: [UUID: String] = [:]
    private(set) var isRunning = false
    private(set) var summary: String?
    /// Called with the journal of a run that changed something.
    var onRun: (Journal) -> Void = { _ in }

    private var lastRun: (id: UUID, sources: [String])?

    var action: RenameAction? {
        switch actionKind {
        case .rename: .rename
        case .move: destination.map { .move(to: $0.path) }
        case .copy: destination.map { .copy(to: $0.path) }
        }
    }

    var runnableCount: Int { previews.filter(\.isRunnable).count }
    var problemCount: Int { previews.filter { $0.problem != nil }.count }

    private func refresh() {
        // Without a destination, show the names as a plain rename so the methods can still be tried out.
        previews = RenameEngine.preview(items, methods: methods, action: action ?? .rename)
        if action == nil {
            for index in previews.indices { previews[index].isChanged = false }
        }
    }

    // MARK: - Items

    /// Adds files. A folder stands for what is directly inside it.
    func add(_ urls: [URL]) {
        var known = Set(items.map(\.path))
        var added: [RenameItem] = []
        for url in urls {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let entries: [URL]
            if isFolder {
                let children = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
                entries = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                entries = [url]
            }
            for entry in entries where known.insert(entry.path).inserted {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                added.append(RenameItem(path: entry.path, isDirectory: values?.isDirectory ?? false, modified: values?.contentModificationDate))
            }
        }
        guard !added.isEmpty else { return }
        summary = nil
        errors = [:]
        items += added
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear() {
        items = []
        errors = [:]
        summary = nil
    }

    // MARK: - Methods

    func addMethod(_ kind: RenameMethod.Kind) {
        methods.append(RenameMethod(kind))
    }

    func removeMethod(_ id: UUID) {
        methods.removeAll { $0.id == id }
    }

    func moveMethod(_ id: UUID, by offset: Int) {
        guard let index = methods.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard methods.indices.contains(target) else { return }
        methods.swapAt(index, target)
    }

    // MARK: - Run

    func execute() {
        guard let action, !isRunning else { return }
        let ready = previews.filter(\.isRunnable)
        guard let first = ready.first else { return }
        let steps = ready.map { Executor.Step(id: $0.id, operations: [RenameEngine.operation(for: $0, action: action)]) }
        isRunning = true
        errors = [:]
        summary = nil

        Task {
            let run = await Executor().run(steps: steps, root: PathUtil.parent(first.item.path), batch: true)
            var failures: [UUID: String] = [:]
            for result in run.results {
                if let error = result.error { failures[result.id] = error }
            }
            // What was done leaves the list; what failed stays, with its reason.
            let done = Set(run.results.filter(\.succeeded).map(\.id))
            lastRun = (run.journal.id, ready.filter { done.contains($0.id) }.map(\.item.path))
            items.removeAll { done.contains($0.id) }
            errors = failures
            let verb = actionKind.title
            summary = failures.isEmpty ? "已\(verb) \(done.count) 项" : "已\(verb) \(done.count) 项，\(failures.count) 项没有完成"
            isRunning = false
            if !run.journal.entries.isEmpty { onRun(run.journal) }
        }
    }

    /// After an undo of this mode's last run, the files are back: list them again.
    /// True when the run that was undone was this mode's.
    @discardableResult
    func reverted(_ journal: Journal) -> Bool {
        guard let lastRun, lastRun.id == journal.id else { return false }
        self.lastRun = nil
        add(lastRun.sources.map { URL(fileURLWithPath: $0) })
        summary = "已撤销，文件回到列表里"
        return true
    }
}
