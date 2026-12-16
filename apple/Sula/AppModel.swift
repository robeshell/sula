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
    /// The folders being organized: one, or several opened together.
    private(set) var roots: [URL] = []
    var root: URL? { roots.first }
    private(set) var plans: [UnitPlan] = []
    private(set) var results: [UUID: Executor.UnitResult] = [:]
    /// The run undo takes back next. Each mode has its own: undoing in batch rename
    /// never touches what the organize mode did, and the reverse.
    var lastJournal: Journal? { mode == .batch ? lastBatchJournal : lastOrganizeJournal }
    private var lastOrganizeJournal: Journal?
    private var lastBatchJournal: Journal?
    /// Where files went on a disk with no Trash, when the disk in use has such a place.
    private(set) var shelf: URL?
    private(set) var hasKey: Bool
    private(set) var summary: String?
    var checked: Set<UUID> = []
    /// Shows only the cards whose name contains this.
    var filter = ""
    var selection: UUID?
    var notice: Notice?
    var isPickingFolder = false
    // What the window shows, kept here so the menu bar can ask for it too.
    var showingInspector = true
    var isConfirmingRun = false
    var isConfirmingUndo = false
    var isShowingCleanup = false

    /// Download leftovers found in the picked folder. Never selected for the user.
    private(set) var leftovers: [Leftover] = []
    private(set) var leftoverErrors: [String: String] = [:]
    var leftoverChecked: Set<String> = []
    private(set) var isCleaning = false
    /// Opened folders that hold several things (Downloads, a share root, a single file's folder).
    private var containerRoots: Set<String> = []
    /// Merged plans the user split apart: their folders are not merged again until read anew.
    private var keepApart: Set<UUID> = []
    /// The selection made for the user, replaced freely until they pick one themselves.
    private var autoSelected: UUID?
    /// Plans the user asked to organize again, so a later change of title keeps doing so.
    private var refreshing: Set<UUID> = []

    /// What the user said the built-in rules got wrong. The words are kept between runs.
    private(set) var rules = Rules(
        junkWords: UserDefaults.standard.stringArray(forKey: "junkWords") ?? [],
        keepWords: UserDefaults.standard.stringArray(forKey: "keepWords") ?? [])

    /// Units the agent is being asked about right now.
    private(set) var advising: Set<UUID> = []
    /// What the agent already answered, so reading a folder again does not ask again.
    private var adviceMemory = AdviceMemory()
    /// How many new questions went to the agent since the folders were opened.
    private var askedCount = 0
    /// The agent is asked about this many cards by itself; the rest wait for the user to say so.
    static let autoAdviceLimit = 8
    /// What organized folders say about themselves (their NFO and poster), read when one
    /// is shown: often they are not looked up on TMDB, and when they are, this fills
    /// in what the lookup lacks.
    private(set) var localInfo: [UUID: LocalInfo] = [:]
    /// Whether the AI is asked at all, and the service it is asked at. The key is in the keychain.
    private(set) var aiEnabled = UserDefaults.standard.bool(forKey: "aiEnabled")
    private(set) var aiEndpoint = UserDefaults.standard.string(forKey: "aiEndpoint") ?? ""
    private(set) var aiModel = UserDefaults.standard.string(forKey: "aiModel") ?? ""
    private(set) var aiKey = ""
    private static let aiAccount = "ai"

    /// The service to ask, when suggestions are on and it is filled in.
    var ai: AIService? {
        let service = AIService(endpoint: aiEndpoint, model: aiModel, key: aiKey)
        return aiEnabled && service.url != nil ? service : nil
    }

    /// Saves the AI settings and asks again about what is open. False when the key could not be stored.
    func saveAI(enabled: Bool, service: AIService) -> Bool {
        aiEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "aiEnabled")
        // Turned off: what was filled in stays as it is, for turning it on again.
        guard enabled else { return true }
        guard Keychain.write(service.key, account: Self.aiAccount) else { return false }
        aiEndpoint = service.endpoint
        aiModel = service.model
        aiKey = service.key
        UserDefaults.standard.set(service.endpoint, forKey: "aiEndpoint")
        UserDefaults.standard.set(service.model, forKey: "aiModel")
        adviceMemory = AdviceMemory()
        askedCount = 0
        guard phase == .review else { return true }
        for index in plans.indices where plans[index].advice?.isError == true { plans[index].advice = nil }
        Task {
            await askAgent()
            await mergeShows()
        }
        return true
    }

    /// Checks a service with one short question, without saving it.
    func test(ai service: AIService) async -> String? {
        do {
            try await ChatAdvisor(service).check()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// How far the run is, in cards.
    private(set) var runProgress: (done: Int, total: Int)?
    private(set) var isStoppingRun = false
    private var runTask: Task<Void, Never>?
    /// Called once when the folders have been read again.
    private var afterRead: (() -> Void)?
    private var tmdbKey: String?
    private var work: Task<Void, Never>?
    private let store = JournalStore.standard
    private static let keyAccount = "tmdb"

    static let shared = AppModel()

    private static var isDemo: Bool {
        #if DEBUG
            DemoProvider.isEnabled
        #else
            false
        #endif
    }

    init() {
        // Recent folders were dropped; take away the paths older versions kept.
        UserDefaults.standard.removeObject(forKey: "recentFolders")
        // The demo answers from canned titles: no need to ask the keychain, which asks the
        // user again after every rebuild.
        let key = Self.isDemo ? nil : Keychain.read(Self.keyAccount)
        tmdbKey = key
        hasKey = key != nil
        // Suggestions used to come from a command-line agent; that setting is gone.
        UserDefaults.standard.removeObject(forKey: "agent")
        if aiEnabled, !Self.isDemo { aiKey = Keychain.read(Self.aiAccount) ?? "" }
        #if DEBUG
        if DemoProvider.isEnabled { hasKey = true }
        #endif
        store.prune()
        lastOrganizeJournal = store.latest(pending: true, batch: false)
        lastBatchJournal = store.latest(pending: true, batch: true)
        batch.onRun = { [weak self] journal in self?.lastBatchJournal = journal }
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
        ai.map { RememberingAdvisor(ChatAdvisor($0), memory: adviceMemory) }
    }

    /// The key as stored, read when Settings opens: off, it was never read at launch.
    func loadAIKey() -> String {
        if aiKey.isEmpty { aiKey = Keychain.read(Self.aiAccount) ?? "" }
        return aiKey
    }

    var selectedPlan: UnitPlan? {
        plans.first { $0.id == selection }
    }

    /// The leftovers inside this plan's own folder. A loose film shares its folder, so it has none.
    func leftovers(of plan: UnitPlan) -> [Leftover] {
        guard plan.unit.looseFile == nil else { return [] }
        let folder = currentPath(plan.unit.node.path, in: plan) + "/"
        return leftovers.filter { $0.path.hasPrefix(folder) }
    }

    /// Ticked leftovers that go with the next run: those in the folders being organized.
    var leftoversWithRun: [Leftover] {
        plans.filter { checked.contains($0.id) && $0.isExecutable }
            .flatMap(leftovers(of:))
            .filter { leftoverChecked.contains($0.path) }
    }

    var runTitle: String {
        guard executableCount > 0 else { return "没有可整理的项目" }
        let junk = leftoversWithRun.count
        return junk > 0 ? "滑动整理 \(executableCount) 项，清理 \(junk) 个残留" : "滑动整理 \(executableCount) 项"
    }

    /// Shows something as soon as there is something: the first plan that needs the user,
    /// else the first. Leaves a selection the user made alone.
    private func selectForAttention(after id: UUID? = nil) {
        func needsUser(_ plan: UnitPlan) -> Bool { plan.status == .uncertain || plan.status == .unmatched }
        if let id {
            // Confirmed one: on to the next that needs confirming, if any.
            guard selection == id, let index = plans.firstIndex(where: { $0.id == id }) else { return }
            let next = plans[(index + 1)...].first(where: needsUser) ?? plans[..<index].first(where: needsUser)
            if let next { selection = next.id }
            return
        }
        guard selection == nil || selection == autoSelected else { return }
        autoSelected = (plans.first(where: needsUser) ?? plans.first)?.id
        selection = autoSelected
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
    /// - Parameter adding: dropped in rather than picked: joins what is already open,
    ///   so the cards being worked on stay as they are.
    func openFolder(_ urls: [URL], adding: Bool = false) {
        guard phase != .executing, !batch.isRunning, !urls.isEmpty else { return }
        mode = .organize
        if adding, phase == .review, !roots.isEmpty {
            open(roots + urls, keeping: true)
        } else {
            open(urls)
        }
    }

    /// Reads the open folders again, for files that arrived or changed since.
    func reload() {
        guard !roots.isEmpty, phase == .review else { return }
        open(roots)
    }

    /// - Parameter keeping: read the folders again without starting over: a card whose
    ///   files are as they were keeps its match, its confirmation and its tick.
    func open(_ urls: [URL], keeping: Bool = false) {
        guard phase != .executing else { return }
        let urls = Self.outermost(urls)
        guard !urls.isEmpty else { return }
        work?.cancel()
        roots = urls
        if !keeping {
            plans = []
            checked = []
            results = [:]
            selection = nil
            filter = ""
            summary = nil
            askedCount = 0
            keepApart = []
            refreshing = []
            localInfo = [:]
            phase = .scanning

            leftovers = []
            leftoverChecked = []
            leftoverErrors = [:]
        }

        let rules = rules
        work = Task {
            let outcomes = await Task.detached(priority: .userInitiated) {
                urls.map { url in Result { try Self.read(url, rules: rules) } }
            }.value
            guard !Task.isCancelled else { return }
            var units: [MediaUnit] = []
            var junk: [Leftover] = []
            var readable: [URL] = []
            var containers = Set<String>()
            var failures: [String] = []
            for (url, outcome) in zip(urls, outcomes) {
                switch outcome {
                case .success(let found):
                    readable.append(url)
                    units += found.units
                    junk += found.leftovers
                    if found.isContainer { containers.insert(url.path) }
                case .failure(let error):
                    failures.append(error.localizedDescription)
                }
            }
            guard !readable.isEmpty else {
                roots = []
                plans = []
                phase = .idle
                notice = Notice(title: "无法读取这个位置", message: failures.joined(separator: "\n"))
                return
            }
            if !failures.isEmpty {
                notice = Notice(title: "有些位置没有读到", message: failures.joined(separator: "\n"))
            }
            roots = readable
            containerRoots = containers
            leftovers = junk
            leftoverChecked.formIntersection(junk.map(\.path))
            plans = keeping ? carriedOver(to: units) : units.map(Organizer.initialPlan)
            let ids = Set(plans.map(\.id))
            checked.formIntersection(ids)
            results = results.filter { ids.contains($0.key) }
            if let selection, !ids.contains(selection) { self.selection = nil }
            phase = .review
            selectForAttention()
            afterRead?()
            afterRead = nil
            findShelf()
            await resolvePending()
            selectForAttention()
        }
    }

    /// What a unit is on disk, whatever it was read as: its place and its videos.
    private static func key(_ unit: MediaUnit) -> String {
        ([unit.path] + unit.videos.map(\.path).sorted()).joined(separator: "\n")
    }

    /// The plans for a fresh reading of the folders, reusing the ones already made where
    /// the files are unchanged. Anything that ran is read anew: its files have moved.
    private func carriedOver(to units: [MediaUnit]) -> [UnitPlan] {
        let fresh = Set(units.map(Self.key))
        var single: [String: UnitPlan] = [:]
        var merged: [String: UnitPlan] = [:]
        var absorbed = Set<String>()
        for plan in plans where results[plan.id] == nil {
            if plan.mergedFrom.isEmpty {
                single[Self.key(plan.unit)] = plan
                continue
            }
            // A merged plan stands only while every folder it merged is still as it was.
            let parts = plan.mergedFrom.map { Self.key($0.unit) }
            guard fresh.isSuperset(of: parts), let first = units.first(where: { parts.contains(Self.key($0)) }) else { continue }
            merged[Self.key(first)] = plan
            absorbed.formUnion(parts)
        }
        return units.compactMap { unit in
            let key = Self.key(unit)
            if let plan = merged[key] { return plan }
            if absorbed.contains(key) { return nil }
            return single[key] ?? Organizer.initialPlan(unit)
        }
    }

    /// One opened folder or file: the things to organize in it and its download leftovers.
    nonisolated private static func read(_ url: URL, rules: Rules) throws -> (units: [MediaUnit], leftovers: [Leftover], isContainer: Bool) {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let tree = try Scanner.scan(url)
        let container = !isFolder || Scanner.isSharedLocation(url.path)
        return (
            rules.units(in: tree, rootIsContainer: container),
            Cleanup.leftovers(in: tree, rootIsContainer: container, rules: rules), container
        )
    }

    /// Drops repeats and anything inside another of the list, so each file is read once.
    nonisolated static func outermost(_ urls: [URL]) -> [URL] {
        let paths = urls.map { $0.standardizedFileURL.path }
        var out: [URL] = []
        var seen = Set<String>()
        for (url, path) in zip(urls, paths) {
            if paths.contains(where: { $0 != path && path.hasPrefix($0 + "/") }) { continue }
            if seen.insert(path).inserted { out.append(url) }
        }
        return out
    }

    /// How a set of opened folders is named: the folder, or the first and how many.
    static func title(of urls: [URL]) -> String {
        guard let first = urls.first else { return "Sula" }
        return urls.count == 1 ? first.lastPathComponent : "\(first.lastPathComponent) 等 \(urls.count) 个"
    }

    func close() {
        guard phase != .executing else { return }
        work?.cancel()
        roots = []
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

    // MARK: - Corrections

    /// The file behind a card the user may call "not a film": a film's single video.
    func filmFile(of plan: UnitPlan) -> URL? {
        guard plan.unit.kind == .movie, plan.status != .done, phase == .review else { return nil }
        let files = videos(of: plan)
        return files.count == 1 ? files[0] : nil
    }

    /// What the user may say about how a card's folder was read, when the rules got the
    /// kind wrong: several films that are really one show, or the reverse.
    func kindCorrection(for plan: UnitPlan) -> (folder: String, kind: MediaKind, title: String)? {
        guard phase == .review, plan.status != .done, results[plan.id] == nil, plan.mergedFrom.isEmpty else { return nil }
        let folder = plan.unit.node.path
        if plan.unit.looseFile != nil {
            guard plan.unit.kind == .movie else { return nil }
            // A shared place (Downloads, a share's top) is never one show.
            if containerRoots.contains(folder) { return nil }
            return (folder, .show, "这个文件夹是一部剧")
        }
        if plan.unit.kind == .show, plan.unit.videos.count > 1, plan.unit.videos.allSatisfy({ $0.dir == folder }) {
            return (folder, .movie, "这些是各自独立的电影")
        }
        return nil
    }

    /// Reads the folder as the user said. Other cards stay as they are.
    func setKind(_ kind: MediaKind, forFolder folder: String) {
        rules.kinds[folder] = kind
        if phase == .review, !roots.isEmpty { open(roots, keeping: true) }
    }

    /// Cards waiting only for a yes to the title the AI named. Merges are left out:
    /// they move files between folders and are looked at one by one.
    var suggestedByAI: [UnitPlan] {
        plans.filter {
            $0.status == .uncertain && $0.advice?.pickedMatch == true && $0.match != nil && $0.mergedFrom.isEmpty
                && !advising.contains($0.id)
        }
    }

    /// The user's yes to all of them at once.
    func confirmSuggested() {
        for plan in suggestedByAI {
            if let match = plan.match { choose(match, for: plan.id) }
        }
    }

    /// The file is a leftover, not a film. With `word`, so is every file named like it, from now on.
    func markNotFilm(_ file: URL, remembering word: String? = nil) {
        if let word { remember(word, junk: true) } else { rules.junkPaths.insert(file.path) }
        rules.keepPaths.remove(file.path)
        if phase == .review, !roots.isEmpty { open(roots, keeping: true) }
    }

    /// The file is not a leftover. With `word`, neither is any file named like it, from now on.
    func keep(_ item: Leftover, remembering word: String? = nil) {
        let wasNamed = rules.isJunk(item.path)
        if let word { remember(word, junk: false) } else { rules.keepPaths.insert(item.path) }
        rules.junkPaths.remove(item.path)
        leftovers.removeAll { $0.path == item.path }
        leftoverChecked.remove(item.path)
        // A file called "not a film" earlier and kept now is a film again.
        if wasNamed, phase == .review, !roots.isEmpty { open(roots, keeping: true) }
    }

    func remember(_ word: String, junk: Bool) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        rules.junkWords.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
        rules.keepWords.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
        if junk { rules.junkWords.append(word) } else { rules.keepWords.append(word) }
        saveRules()
    }

    func forget(_ word: String) {
        rules.junkWords.removeAll { $0 == word }
        rules.keepWords.removeAll { $0 == word }
        saveRules()
    }

    /// A rule was added or removed in Settings: read the open folders by the new rules.
    func rulesChanged() {
        if phase == .review, !roots.isEmpty { open(roots, keeping: true) }
    }

    /// Folders or files from the Dock or Finder go to whichever mode is showing.
    func openFromOutside(_ urls: [URL]) {
        if mode == .batch, canSwitchMode {
            batch.add(urls)
        } else {
            openFolder(urls, adding: true)
        }
    }

    /// Looks for the shelf on the disks in use. Off the main thread: a share may be slow to answer.
    private func findShelf(near others: [URL] = []) {
        let places = roots + others
        Task {
            shelf = await Task.detached { places.lazy.compactMap { Executor.shelf(onDiskOf: $0) }.first }.value
        }
    }

    private func saveRules() {
        UserDefaults.standard.set(rules.junkWords, forKey: "junkWords")
        UserDefaults.standard.set(rules.keepWords, forKey: "keepWords")
    }

    // MARK: - Cleanup

    /// Reads the folder again for leftovers: organizing renames folders, so the list
    /// from the first scan no longer points at the right places.
    private func refreshLeftovers() async {
        guard !roots.isEmpty else { return }
        let roots = roots
        let containers = containerRoots
        let rules = rules
        let found = await Task.detached {
            roots.flatMap { root in
                (try? Scanner.scan(root)).map {
                    Cleanup.leftovers(in: $0, rootIsContainer: containers.contains(root.path), rules: rules)
                } ?? []
            }
        }.value
        guard self.roots == roots else { return }
        leftovers = found
        leftoverChecked.formIntersection(found.map(\.path))
        leftoverErrors = [:]
    }

    /// Moves the ticked leftovers to the Trash. Its own run in the journal, so it can be undone.
    func cleanUp() {
        guard let root, phase == .review, !isCleaning else { return }
        let others = roots.dropFirst().map(\.path)
        let chosen = leftovers.filter { leftoverChecked.contains($0.path) }
        guard !chosen.isEmpty else { return }
        isCleaning = true
        let store = store
        let roots = roots
        let containers = containerRoots
        Task {
            let ids = Dictionary(uniqueKeysWithValues: chosen.map { (UUID(), $0.path) })
            var steps = ids.map { Executor.Step(id: $0.key, operations: [.trash($0.value)]) }
            // Folders that held only these files go too, in the same run, so undo brings them back.
            let removed = Set(chosen.map(\.path))
            let emptied = await Task.detached {
                roots.flatMap { root in
                    (try? Scanner.scan(root)).map {
                        Cleanup.emptiedFolders(removing: removed, in: $0, includeRoot: !containers.contains(root.path))
                    } ?? []
                }
            }.value
            if !emptied.isEmpty { steps.append(Executor.Step(id: UUID(), operations: emptied.map { .removeEmptyDirectory($0) })) }
            let run = await Executor(store: store).run(steps: steps, root: root.path, otherRoots: others)
            if !run.journal.entries.isEmpty { lastOrganizeJournal = run.journal }
            findShelf()
            var errors: [String: String] = [:]
            for result in run.results {
                if let path = ids[result.id], let error = result.error { errors[path] = error }
            }
            let moved = chosen.count - errors.count
            let shelved = run.results.filter { ids[$0.id] != nil && $0.succeeded && !$0.warnings.isEmpty }.count
            let removedFolders = run.journal.entries.filter { $0.kind == .removedDirectory }.count
            var told: [String] = []
            if moved > shelved { told.append("已把 \(moved - shelved) 个文件移到废纸篓") }
            if shelved > 0 { told.append("\(shelved) 个所在的盘没有废纸篓，放进了盘上的「\(Executor.shelfName)」") }
            if removedFolders > 0 { told.append("删掉了空下来的 \(removedFolders) 个文件夹") }
            if !errors.isEmpty { told.append("\(errors.count) 个没有动") }
            let message = told.joined(separator: "，")
            leftovers.removeAll { leftoverChecked.contains($0.path) && errors[$0.path] == nil }
            leftoverChecked = Set(errors.keys)
            leftoverErrors = errors
            isCleaning = false
            if moved > 0 {
                // Plans were made from the old listing; read the folders again so none refers to a removed file.
                let remaining = roots.filter { FileManager.default.fileExists(atPath: $0.path) }
                guard !remaining.isEmpty else {
                    close()
                    summary = message
                    return
                }
                open(remaining)
                summary = message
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
        // Things of one show become one card first, so the agent is asked about it once
        // and its answer moves them all together.
        await mergeShows()
        await askAgent()
        await mergeShows()
    }

    /// Shows that turned out to be one title spread over several folders become one plan
    /// each. Never ticked: merging moves files between folders, so the user confirms it.
    private func mergeShows() async {
        guard let organizer, phase == .review else { return }
        for group in organizer.mergeGroups(plans, keepApart: keepApart) {
            guard let merged = await organizer.merge(group) else { continue }
            // Merge only what is still as it was: the user may have picked another title meanwhile.
            let ids = group.map(\.id)
            let unchanged = group.allSatisfy { member in
                plans.first { $0.id == member.id }.map { $0.match?.id == member.match?.id } ?? false
            }
            guard phase == .review, unchanged else { continue }
            let index = plans.firstIndex { ids.contains($0.id) } ?? plans.endIndex
            let wasSelected = selection.map(ids.contains) ?? false
            plans.removeAll { ids.contains($0.id) }
            plans.insert(merged, at: min(index, plans.endIndex))
            checked.subtract(ids)
            if wasSelected { selection = merged.id }
            Organizer.flagDuplicateTargets(&plans)
        }
    }

    /// Takes a merged plan apart again, one plan per folder as before.
    func split(_ id: UUID) {
        guard phase == .review, let index = plans.firstIndex(where: { $0.id == id }), !plans[index].mergedFrom.isEmpty
        else { return }
        let parts = plans[index].mergedFrom
        keepApart.formUnion(parts.map(\.id))
        plans.replaceSubrange(index...index, with: parts)
        checked.remove(id)
        selection = parts.first?.id
        Organizer.flagDuplicateTargets(&plans)
        for part in parts where plans.first(where: { $0.id == part.id })?.status == .ready {
            checked.insert(part.id)
        }
    }

    /// Cards the agent could be asked about and has not been: over the automatic limit.
    var unasked: [UnitPlan] {
        guard ai != nil, phase == .review, pendingCount == 0, advising.isEmpty else { return [] }
        return plans.filter(\.wantsAdvice)
    }

    /// The user's own request: ask about one card, or about all that are left.
    func askAI(about id: UUID? = nil) {
        guard phase == .review else { return }
        Task {
            await askAgent(only: id, limited: false)
            await mergeShows()
        }
    }

    /// Hands what the rules could not settle to the agent, two at a time. Its answer
    /// replaces the plan as a suggestion; nothing is ticked for the user.
    /// - Parameter limited: asked without the user saying so: only so many new questions
    ///   per opening. Answers already known cost nothing and are always used.
    private func askAgent(only: UUID? = nil, limited: Bool = true) async {
        guard let organizer, organizer.hasAdvisor else { return }
        var room = limited ? max(0, Self.autoAdviceLimit - askedCount) : Int.max
        let chosen = plans.filter { plan in
            guard plan.wantsAdvice, !advising.contains(plan.id), only == nil || plan.id == only else { return false }
            if adviceMemory[AdviceRequest(plan)] != nil { return true }
            guard room > 0 else { return false }
            room -= 1
            askedCount += 1
            return true
        }
        var waiting = chosen.makeIterator()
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
    /// An organized folder may be organized again: nothing in it is out of place, so
    /// only the user can ask.
    func canReorganize(_ plan: UnitPlan) -> Bool {
        guard plan.status == .done, phase == .review, hasKey, plan.mergedFrom.isEmpty else { return false }
        // Just organized here: its files moved, so it is read again first.
        if let result = results[plan.id] { return result.succeeded }
        return Planner.isSettled(plan.unit)
    }

    /// Looks the folder up again and plans it with its old NFO and artwork set aside.
    /// Ticked for the user, who just asked for it; the run is still theirs to start.
    func reorganize(_ id: UUID) {
        guard let organizer, let plan = plans.first(where: { $0.id == id }), canReorganize(plan) else { return }
        if results[id] != nil {
            // The card describes the files as they were before the run: read the folders
            // again, then organize the card that now holds this one's video.
            guard let video = videos(of: plan).first?.path else { return }
            open(roots, keeping: true)
            afterRead = { [weak self] in
                guard let self, let fresh = plans.first(where: { $0.unit.videos.contains { $0.path == video } }) else { return }
                selection = fresh.id
                if results[fresh.id] == nil { reorganize(fresh.id) }
            }
            return
        }
        refreshing.insert(id)
        Task {
            let again = await organizer.resolve(plan.unit, choice: plan.match, candidates: plan.candidates, refresh: true)
            apply(again)
        }
    }

    func choose(_ candidate: Candidate, for id: UUID) {
        guard let organizer, let plan = plans.first(where: { $0.id == id }) else { return }
        // Another title for a folder that is already organized: its NFO and artwork are the
        // old title's, so they are set aside and written anew.
        let refresh = Planner.isSettled(plan.unit) && (plan.match?.id != candidate.id || refreshing.contains(id))
        if refresh { refreshing.insert(id) }
        Task {
            // Another title for a merged card: its parts are gathered again for that show,
            // and merging them is confirmed anew.
            if !plan.mergedFrom.isEmpty, candidate.id != plan.match?.id || candidate.kind != plan.match?.kind,
                var again = await organizer.rematch(plan, choice: candidate)
            {
                again.candidates = plan.candidates
                apply(again)
                return
            }
            var chosen = await organizer.resolve(plan.unit, choice: candidate, candidates: plan.candidates, refresh: refresh)
            chosen.mergedFrom = plan.mergedFrom
            apply(chosen)
            if chosen.status == .ready { selectForAttention(after: id) }
            await mergeShows()
        }
    }

    /// Searches TMDB for the card's candidates. Returns what to tell the user when
    /// there is nothing to show, said beside the search field.
    func search(_ query: String, for id: UUID) async -> String? {
        guard let organizer, let index = plans.firstIndex(where: { $0.id == id }) else { return nil }
        let kind = plans[index].unit.kind
        do {
            let found = try await organizer.search(query, kind: kind)
            guard let index = plans.firstIndex(where: { $0.id == id }) else { return nil }
            if found.isEmpty { return "TMDB 上没有「\(query)」的结果" }
            plans[index].candidates = found
            return nil
        } catch {
            return "搜索失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Execute and undo

    func execute() {
        guard let root, phase == .review else { return }
        let others = roots.dropFirst().map(\.path)
        let selected = plans.filter { checked.contains($0.id) && $0.isExecutable }
        guard !selected.isEmpty else { return }
        // Ticked leftovers in those folders go first, in the same run: one undo brings
        // back both, and the folder is renamed without them.
        let junk = leftoversWithRun
        let junkIDs = Set(junk.map { _ in UUID() })
        let junkSteps = zip(junkIDs, junk).map { Executor.Step(id: $0, operations: [.trash($1.path)]) }
        phase = .executing
        summary = nil
        runProgress = (0, selected.count)
        isStoppingRun = false
        let store = store

        let roots = roots
        let containers = containerRoots
        runTask = Task {
            var steps = junkSteps + selected.map { Executor.Step(id: $0.id, operations: $0.operations) }
            // Folders that held only those leftovers go last, under the names the run
            // gives them. Only an empty folder is removed, so a wrong guess does nothing.
            let removed = Set(junk.map(\.path))
            let emptied = removed.isEmpty ? [] : await Task.detached {
                roots.flatMap { root in
                    (try? Scanner.scan(root)).map {
                        Cleanup.emptiedFolders(removing: removed, in: $0, includeRoot: !containers.contains(root.path))
                    } ?? []
                }
            }.value
            let tidyID = UUID()
            if !emptied.isEmpty {
                let after = emptied.map { path in selected.reduce(path) { $1.pathAfterRun($0) } }
                steps.append(Executor.Step(id: tidyID, operations: after.map { .removeEmptyDirectory($0) }))
            }
            let run = await Executor(store: store).run(steps: steps, root: root.path, otherRoots: others) { [weak self] result in
                if !junkIDs.contains(result.id), result.id != tidyID { await self?.record(result) }
            }
            if !run.journal.entries.isEmpty { lastOrganizeJournal = run.journal }
            findShelf()
            let organized = run.results.filter { !junkIDs.contains($0.id) && $0.id != tidyID }
            let failed = organized.filter { !$0.succeeded }.count
            let succeeded = organized.count - failed
            let cleaned = run.results.filter { junkIDs.contains($0.id) && $0.succeeded }.count
            let notStarted = selected.count - organized.count
            var told = failed == 0 ? "已整理 \(succeeded) 项" : "已整理 \(succeeded) 项，\(failed) 项没有完成"
            if notStarted > 0 { told += "，停下时还有 \(notStarted) 项没有开始" }
            if cleaned > 0 { told += "，清理了 \(cleaned) 个残留" }
            if cleaned < junk.count { told += "，\(junk.count - cleaned) 个残留没有动" }
            summary = told
            followRenamedRoots(selected, organized)
            runProgress = nil
            isStoppingRun = false
            phase = .review
            await refreshLeftovers()
        }
    }

    /// Stops the run after the card being worked on. What is done stays, and can be undone.
    func stopRun() {
        guard phase == .executing else { return }
        isStoppingRun = true
        runTask?.cancel()
    }

    private func record(_ result: Executor.UnitResult) {
        if let progress = runProgress { runProgress = (progress.done + 1, progress.total) }
        results[result.id] = result
        checked.remove(result.id)
        if result.succeeded, let index = plans.firstIndex(where: { $0.id == result.id }) {
            plans[index].status = .done
        }
    }

    /// Keeps pointing at the opened folders after a run: a renamed one under its new
    /// name, one a merge emptied and removed not at all.
    private func followRenamedRoots(_ executed: [UnitPlan], _ results: [Executor.UnitResult]) {
        let ran = executed.filter { plan in results.first { $0.id == plan.id }?.succeeded == true }
        var updated: [URL] = []
        for root in roots {
            let path = ran.reduce(root.path) { path, plan in plan.pathAfterRun(path) }
            guard FileManager.default.fileExists(atPath: path) else { continue }
            if containerRoots.contains(root.path) { containerRoots.insert(path) }
            let url = URL(fileURLWithPath: path)
            if !updated.contains(url) { updated.append(url) }
        }
        guard !updated.isEmpty, updated != roots else { return }
        roots = updated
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
            // The run before it, of the same mode, is the next one undo takes back.
            if journal.batch == true {
                lastBatchJournal = store.latest(pending: true, batch: true)
            } else {
                lastOrganizeJournal = store.latest(pending: true, batch: false)
            }
            findShelf(near: journal.roots.map { URL(fileURLWithPath: $0) })
            if !result.problems.isEmpty {
                notice = Notice(title: "有些改动没有撤回", message: (result.problems + result.notes).joined(separator: "\n"))
            } else if !result.notes.isEmpty {
                notice = Notice(title: "已撤销", message: result.notes.joined(separator: "\n"))
            }
            // A run from an earlier launch is known by its own mark.
            let wasBatch = batch.reverted(journal) || journal.batch == true
            // Re-read the organize list only when it is showing something.
            guard !roots.isEmpty else { return }
            if wasBatch {
                // A batch rename's folder is not this list's: stay on the open folders,
                // read again in case the renamed files are among them.
                let still = roots.filter { FileManager.default.fileExists(atPath: $0.path) }
                if still.isEmpty { close() } else { open(still, keeping: true) }
            } else {
                let back = journal.roots.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
                if back.isEmpty { close() } else { open(back) }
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

    // MARK: - On disk

    func loadLocalInfo(for plan: UnitPlan) async {
        guard plan.status == .done, localInfo[plan.id] == nil else { return }
        let unit = plan.unit
        guard let info = await Task.detached(operation: { LocalInfoReader.read(unit) }).value else { return }
        localInfo[plan.id] = info
    }

    /// Where a unit's videos are now: once its plan has run, they are wherever the moves put them.
    func videos(of plan: UnitPlan) -> [URL] {
        plan.unit.videos.map { URL(fileURLWithPath: currentPath($0.path, in: plan)) }
    }

    /// What Finder shows for a unit: the film's video, or the show's folder.
    func location(of plan: UnitPlan) -> URL {
        let isFile = plan.unit.kind == .movie || plan.unit.looseFile != nil
        let path = isFile ? plan.unit.videos.first?.path ?? plan.unit.path : plan.unit.node.path
        return URL(fileURLWithPath: currentPath(path, in: plan))
    }

    private func currentPath(_ path: String, in plan: UnitPlan) -> String {
        results[plan.id]?.succeeded == true ? plan.pathAfterRun(path) : path
    }

    // MARK: - Display

    /// Paths are shown relative to the folder that contains the picked one.
    func display(_ path: String) -> String {
        let owner = roots.first { path == $0.path || path.hasPrefix($0.path + "/") }
        guard let root = owner ?? roots.first else { return path }
        let base = PathUtil.parent(root.path)
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
    }
}
