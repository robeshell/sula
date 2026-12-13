import Foundation
import Observation
import SulaKit

struct Notice: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// The one piece of state behind the window: the picked folder, its plans, and the last run.
@MainActor @Observable
final class AppModel {
    enum Phase {
        case idle
        case scanning
        case review
        case executing
    }

    enum Mode: String, CaseIterable {
        case organize
        case batch
    }

    var mode = Mode.organize
    let batch = BatchModel()
    private(set) var phase: Phase = .idle
    private(set) var root: URL?
    private(set) var plans: [UnitPlan] = []
    private(set) var results: [UUID: Executor.UnitResult] = [:]
    private(set) var lastJournal: Journal?
    private(set) var hasKey: Bool
    private(set) var summary: String?
    var checked: Set<UUID> = []
    var selection: UUID?
    var notice: Notice?
    var isPickingFolder = false
    // What the window shows, kept here so the menu bar can ask for it too.
    var showingInspector = true
    var isConfirmingRun = false
    var isConfirmingUndo = false
    var isShowingCleanup = false

    /// Folders opened lately, newest first. Only their paths are kept, nothing about what is in them.
    private(set) var recentFolders: [URL] = AppModel.loadRecents()

    /// Download leftovers found in the picked folder. Never selected for the user.
    private(set) var leftovers: [Leftover] = []
    private(set) var leftoverErrors: [String: String] = [:]
    var leftoverChecked: Set<String> = []
    private(set) var isCleaning = false
    private var rootIsContainer = false

    /// Units the agent is being asked about right now.
    private(set) var advising: Set<UUID> = []
    /// Which local agent gives suggestions; nil turns them off.
    var agent: CommandAdvisor.Agent? {
        didSet {
            UserDefaults.standard.set(agent?.rawValue ?? "off", forKey: "agent")
            guard phase == .review else { return }
            for index in plans.indices where plans[index].advice?.isError == true { plans[index].advice = nil }
            Task { await askAgent() }
        }
    }

    private var tmdbKey: String?
    private var work: Task<Void, Never>?
    private let store = JournalStore.standard
    private static let keyAccount = "tmdb"

    static let shared = AppModel()

    init() {
        let key = Keychain.read(Self.keyAccount)
        tmdbKey = key
        hasKey = key != nil
        // agy unless the user picked another agent or turned suggestions off.
        agent = switch UserDefaults.standard.string(forKey: "agent") {
        case "off": nil
        case let name?: CommandAdvisor.Agent(rawValue: name) ?? .agy
        case nil: .agy
        }
        #if DEBUG
        if DemoProvider.isEnabled { hasKey = true }
        #endif
        lastJournal = store.latest().flatMap { $0.undone ? nil : $0 }
        batch.onRun = { [weak self] journal in self?.lastJournal = journal }
        #if DEBUG
        // `-batch <folder>` opens straight into batch rename with that folder's files.
        if let path = UserDefaults.standard.string(forKey: "batch") {
            mode = .batch
            batch.add([URL(fileURLWithPath: path)])
            // `-batchMethods replace,number` starts with those methods added.
            for name in (UserDefaults.standard.string(forKey: "batchMethods") ?? "").split(separator: ",") {
                if let kind = RenameMethod.Kind(rawValue: String(name)) { batch.addMethod(kind) }
            }
        }
        #endif
    }

    private var organizer: Organizer? {
        #if DEBUG
        if DemoProvider.isEnabled { return Organizer(provider: DemoProvider(), advisor: advisor) }
        #endif
        return tmdbKey.map { Organizer(provider: TMDBClient(key: $0), advisor: advisor) }
    }

    private var advisor: Advisor? {
        agent.flatMap { CommandAdvisor(agent: $0) }
    }

    /// False when the chosen agent is not installed on this Mac.
    var agentIsInstalled: Bool {
        agent.map { CommandAdvisor.locate($0) != nil } ?? true
    }

    var selectedPlan: UnitPlan? {
        plans.first { $0.id == selection }
    }

    var executableCount: Int {
        plans.filter { checked.contains($0.id) && $0.isExecutable }.count
    }

    var pendingCount: Int {
        plans.filter { $0.status == .pending }.count
    }

    var canRun: Bool { executableCount > 0 && phase == .review }
    var canUndo: Bool { lastJournal != nil && phase != .executing && !batch.isRunning }
    var canCleanUp: Bool { !leftovers.isEmpty && phase == .review }
    var canSwitchMode: Bool { phase != .executing && !batch.isRunning }

    // MARK: - Scan and match

    /// A folder the user asked for, from the menu, the Dock or a drop: shows it in
    /// the organize view whichever view was showing.
    func openFolder(_ url: URL) {
        guard phase != .executing, !batch.isRunning else { return }
        mode = .organize
        open(url)
    }

    /// Reads the open folder again, for files that arrived or changed since.
    func reload() {
        guard let root, phase == .review else { return }
        open(root)
    }

    func open(_ url: URL) {
        guard phase != .executing else { return }
        work?.cancel()
        remember(url)
        root = url
        plans = []
        checked = []
        results = [:]
        selection = nil
        summary = nil
        phase = .scanning

        leftovers = []
        leftoverChecked = []
        leftoverErrors = [:]

        work = Task {
            do {
                let (units, junk, container) = try await Task.detached(priority: .userInitiated) {
                    let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    let tree = try Scanner.scan(url)
                    let container = !isFolder || Scanner.isSharedLocation(url.path)
                    return (
                        Classifier.units(in: tree, rootIsContainer: container),
                        Cleanup.leftovers(in: tree, rootIsContainer: container), container
                    )
                }.value
                guard !Task.isCancelled else { return }
                rootIsContainer = container
                leftovers = junk
                plans = units.map(Organizer.initialPlan)
                phase = .review
                await resolvePending()
            } catch {
                guard !Task.isCancelled else { return }
                root = nil
                phase = .idle
                forget(url)
                notice = Notice(title: "无法读取这个位置", message: error.localizedDescription)
            }
        }
    }

    func close() {
        guard phase != .executing else { return }
        work?.cancel()
        root = nil
        plans = []
        checked = []
        results = [:]
        selection = nil
        summary = nil
        phase = .idle
        leftovers = []
        leftoverChecked = []
        leftoverErrors = [:]
    }

    // MARK: - Cleanup

    /// Reads the folder again for leftovers: organizing renames folders, so the list
    /// from the first scan no longer points at the right places.
    private func refreshLeftovers() async {
        guard let root else { return }
        let container = rootIsContainer
        let found = await Task.detached {
            (try? Scanner.scan(root)).map { Cleanup.leftovers(in: $0, rootIsContainer: container) }
        }.value
        guard let found, self.root == root else { return }
        leftovers = found
        leftoverChecked.formIntersection(found.map(\.path))
        leftoverErrors = [:]
    }

    /// Moves the ticked leftovers to the Trash. Its own run in the journal, so it can be undone.
    func cleanUp() {
        guard let root, phase == .review, !isCleaning else { return }
        let chosen = leftovers.filter { leftoverChecked.contains($0.path) }
        guard !chosen.isEmpty else { return }
        isCleaning = true
        let store = store
        Task {
            let ids = Dictionary(uniqueKeysWithValues: chosen.map { (UUID(), $0.path) })
            let steps = ids.map { Executor.Step(id: $0.key, operations: [.trash($0.value)]) }
            let run = await Executor(store: store).run(steps: steps, root: root.path)
            if !run.journal.entries.isEmpty { lastJournal = run.journal }
            var errors: [String: String] = [:]
            for result in run.results {
                if let path = ids[result.id], let error = result.error { errors[path] = error }
            }
            let moved = chosen.count - errors.count
            leftovers.removeAll { leftoverChecked.contains($0.path) && errors[$0.path] == nil }
            leftoverChecked = Set(errors.keys)
            leftoverErrors = errors
            isCleaning = false
            if moved > 0 {
                // Plans were made from the old listing; read the folder again so none refers to a removed file.
                open(root)
                summary = errors.isEmpty ? "已把 \(moved) 个文件移到废纸篓" : "\(moved) 个移到了废纸篓，\(errors.count) 个没有动"
                leftoverChecked = Set(errors.keys)
                leftoverErrors = errors
            }
        }
    }

    /// Matches everything still waiting, a few at a time; rows fill in as answers arrive.
    private func resolvePending() async {
        guard let organizer else { return }
        var waiting = plans.filter { $0.status == .pending }.map(\.unit).makeIterator()
        await withTaskGroup(of: UnitPlan.self) { group in
            func addNext() {
                guard let unit = waiting.next() else { return }
                group.addTask { await organizer.resolve(unit) }
            }
            for _ in 0..<6 { addNext() }
            for await plan in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                apply(plan)
                addNext()
            }
        }
        await askAgent()
    }

    /// Hands what the rules could not settle to the agent, two at a time. Its answer
    /// replaces the plan as a suggestion; nothing is ticked for the user.
    private func askAgent() async {
        guard let organizer, organizer.hasAdvisor else { return }
        var waiting = plans.filter { $0.wantsAdvice && !advising.contains($0.id) }.makeIterator()
        await withTaskGroup(of: (UnitPlan, UnitPlan).self) { group in
            @MainActor func addNext() {
                guard let plan = waiting.next() else { return }
                advising.insert(plan.id)
                group.addTask { (plan, await organizer.advise(plan)) }
            }
            for _ in 0..<2 { addNext() }
            for await (asked, answer) in group {
                advising.remove(asked.id)
                if Task.isCancelled {
                    group.cancelAll()
                    continue
                }
                // The user may have decided in the meantime; their choice stands.
                if let now = plans.first(where: { $0.id == asked.id }), now.wantsAdvice { apply(answer) }
                addNext()
            }
        }
    }

    private func apply(_ plan: UnitPlan) {
        guard let index = plans.firstIndex(where: { $0.id == plan.id }) else { return }
        plans[index] = plan
        Organizer.flagDuplicateTargets(&plans)
        if plans[index].status == .ready {
            checked.insert(plan.id)
        } else {
            checked.remove(plan.id)
        }
    }

    func retryFailed() {
        guard phase == .review else { return }
        work?.cancel()
        for index in plans.indices {
            if case .failed = plans[index].status { plans[index].status = .pending }
        }
        work = Task { await resolvePending() }
    }

    /// The user picked a candidate: plan with it and treat it as confirmed.
    func choose(_ candidate: Candidate, for id: UUID) {
        guard let organizer, let plan = plans.first(where: { $0.id == id }) else { return }
        Task {
            apply(await organizer.resolve(plan.unit, choice: candidate, candidates: plan.candidates))
        }
    }

    func search(_ query: String, for id: UUID) async {
        guard let organizer, let index = plans.firstIndex(where: { $0.id == id }) else { return }
        let kind = plans[index].unit.kind
        do {
            let found = try await organizer.search(query, kind: kind)
            guard let index = plans.firstIndex(where: { $0.id == id }) else { return }
            plans[index].candidates = found
            if found.isEmpty { notice = Notice(title: "没有找到", message: "TMDB 上没有「\(query)」的结果。") }
        } catch {
            notice = Notice(title: "搜索失败", message: error.localizedDescription)
        }
    }

    // MARK: - Execute and undo

    func execute() {
        guard let root, phase == .review else { return }
        let selected = plans.filter { checked.contains($0.id) && $0.isExecutable }
        guard !selected.isEmpty else { return }
        phase = .executing
        summary = nil
        let store = store

        Task {
            let run = await Executor(store: store).run(selected, root: root.path) { [weak self] result in
                await self?.record(result)
            }
            if !run.journal.entries.isEmpty { lastJournal = run.journal }
            let failed = run.results.filter { !$0.succeeded }.count
            let succeeded = run.results.count - failed
            summary = failed == 0 ? "已整理 \(succeeded) 项" : "已整理 \(succeeded) 项，\(failed) 项没有完成"
            followRenamedRoot(selected, run.results)
            phase = .review
            await refreshLeftovers()
        }
    }

    private func record(_ result: Executor.UnitResult) {
        results[result.id] = result
        checked.remove(result.id)
        if result.succeeded, let index = plans.firstIndex(where: { $0.id == result.id }) {
            plans[index].status = .done
        }
    }

    /// When the picked folder itself was renamed, keep pointing at it under its new name.
    private func followRenamedRoot(_ executed: [UnitPlan], _ results: [Executor.UnitResult]) {
        guard let plan = executed.first(where: \.unit.isScanRoot), let target = plan.targetPath,
            results.first(where: { $0.id == plan.id })?.succeeded == true
        else { return }
        let folder = plan.unit.kind == .show ? target : PathUtil.parent(target)
        let renamed = URL(fileURLWithPath: folder, isDirectory: true)
        remember(renamed, replacing: root)
        root = renamed
    }

    /// Ticks every unit that is ready. Ones that need confirming stay as the user left them.
    func checkAllReady() {
        guard phase == .review else { return }
        checked.formUnion(plans.filter { $0.status == .ready && $0.isExecutable }.map(\.id))
    }

    func uncheckAll() {
        guard phase == .review else { return }
        checked = []
    }

    func undoLastRun() {
        guard let journal = lastJournal, phase != .executing else { return }
        let store = store
        Task {
            let result = await Task.detached { Executor(store: store).undo(journal) }.value
            lastJournal = nil
            if !result.problems.isEmpty {
                notice = Notice(title: "有些改动没有撤回", message: result.problems.joined(separator: "\n"))
            }
            batch.reverted(journal)
            // Re-read the organize list only when it is showing something.
            if root != nil {
                if FileManager.default.fileExists(atPath: journal.root) {
                    open(URL(fileURLWithPath: journal.root))
                } else {
                    close()
                }
                summary = "已撤销上一次整理"
            }
        }
    }

    // MARK: - Settings

    var savedKey: String { tmdbKey ?? "" }

    func saveKey(_ value: String) -> Bool {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keychain.write(key, account: Self.keyAccount) else { return false }
        tmdbKey = key.isEmpty ? nil : key
        hasKey = tmdbKey != nil
        retryFailed()
        return true
    }

    /// Checks a key against TMDB without saving it.
    func test(key: String) async -> String? {
        do {
            _ = try await TMDBClient(key: key).search("Inception", year: 2010, kind: .movie)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Recent folders

    private static let recentsKey = "recentFolders"
    private static let recentsLimit = 8

    private static func loadRecents() -> [URL] {
        (UserDefaults.standard.stringArray(forKey: recentsKey) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    private func remember(_ url: URL, replacing old: URL? = nil) {
        let drop = Set([url, old].compactMap { $0?.standardizedFileURL.path })
        let kept = recentFolders.filter { !drop.contains($0.standardizedFileURL.path) }
        saveRecents(Array(([url] + kept).prefix(Self.recentsLimit)))
    }

    private func forget(_ url: URL) {
        saveRecents(recentFolders.filter { $0.standardizedFileURL.path != url.standardizedFileURL.path })
    }

    func clearRecents() {
        saveRecents([])
    }

    private func saveRecents(_ folders: [URL]) {
        recentFolders = folders
        UserDefaults.standard.set(folders.map(\.path), forKey: Self.recentsKey)
    }

    // MARK: - On disk

    /// Where a unit's videos are now: once its plan has run, they are wherever the moves put them.
    func videos(of plan: UnitPlan) -> [URL] {
        plan.unit.videos.map { URL(fileURLWithPath: currentPath($0.path, in: plan)) }
    }

    /// What Finder shows for a unit: the film's video, or the show's folder.
    func location(of plan: UnitPlan) -> URL {
        let path = plan.unit.kind == .movie ? plan.unit.videos.first?.path ?? plan.unit.path : plan.unit.node.path
        return URL(fileURLWithPath: currentPath(path, in: plan))
    }

    private func currentPath(_ path: String, in plan: UnitPlan) -> String {
        results[plan.id]?.succeeded == true ? plan.pathAfterRun(path) : path
    }

    // MARK: - Display

    /// Paths are shown relative to the folder that contains the picked one.
    func display(_ path: String) -> String {
        guard let root else { return path }
        let base = PathUtil.parent(root.path)
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
    }
}
