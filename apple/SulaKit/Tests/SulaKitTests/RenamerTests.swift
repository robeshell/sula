import Foundation
import Testing

@testable import SulaKit

@Suite struct RenameEngineTests {
    private func name(_ file: String, _ methods: [RenameMethod], at position: Int = 0, directory: Bool = false, modified: Date? = nil) -> String {
        RenameEngine.name(for: RenameItem(path: "/lib/Shelf/\(file)", isDirectory: directory, modified: modified), at: position, methods: methods).name
    }

    private func method(_ kind: RenameMethod.Kind, _ configure: (inout RenameMethod) -> Void = { _ in }) -> RenameMethod {
        var method = RenameMethod(kind)
        configure(&method)
        return method
    }

    @Test func replacesTextAndKeepsTheExtension() {
        let plain = method(.replace) { $0.find = "IMG"; $0.replacement = "Trip" }
        #expect(name("img_0042.JPG", [plain]) == "Trip_0042.JPG")
        let sensitive = method(.replace) { $0.find = "IMG"; $0.replacement = "Trip"; $0.caseSensitive = true }
        #expect(name("img_0042.JPG", [sensitive]) == "img_0042.JPG")
        // The extension is never touched, even when it matches.
        let ext = method(.replace) { $0.find = "jpg"; $0.replacement = "png" }
        #expect(name("jpg-scan.jpg", [ext]) == "png-scan.jpg")
    }

    @Test func replacesWithRegexAndReportsABadPattern() {
        let swap = method(.replace) { $0.find = #"(\d+)-(\w+)"#; $0.replacement = "$2-$1"; $0.useRegex = true }
        #expect(name("12-report.pdf", [swap]) == "report-12.pdf")
        let broken = method(.replace) { $0.find = "("; $0.useRegex = true }
        let result = RenameEngine.name(for: RenameItem(path: "/a/b.txt"), at: 0, methods: [broken])
        #expect(result.name == "b.txt")
        #expect(result.problem != nil)
    }

    @Test func addsAndRemovesByPosition() {
        #expect(name("a.txt", [method(.add) { $0.text = "x-" }]) == "x-a.txt")
        #expect(name("a.txt", [method(.add) { $0.text = "-x"; $0.place = .end }]) == "a-x.txt")
        #expect(name("abcd.txt", [method(.add) { $0.text = "_"; $0.place = .index; $0.index = 2 }]) == "ab_cd.txt")
        #expect(name("abcdef.txt", [method(.remove) { $0.from = 2; $0.count = 3 }]) == "aef.txt")
        #expect(name("abcdef.txt", [method(.remove) { $0.from = 1; $0.count = 2; $0.fromEnd = true }]) == "abcd.txt")
        #expect(name("abc.txt", [method(.remove) { $0.from = 9; $0.count = 2 }]) == "abc.txt")
        // Counted in characters, so one Chinese character is one.
        #expect(name("第一集正片.mkv", [method(.remove) { $0.from = 1; $0.count = 3 }]) == "正片.mkv")
    }

    @Test func numbersEachItemInOrder() {
        let number = method(.number) { $0.start = 5; $0.step = 5; $0.digits = 3; $0.separator = "_" }
        #expect(name("a.txt", [number], at: 0) == "a_005.txt")
        #expect(name("a.txt", [number], at: 2) == "a_015.txt")
        let leading = method(.number) { $0.place = .start; $0.separator = ". " }
        #expect(name("a.txt", [leading], at: 8) == "09. a.txt")
    }

    @Test func changesCaseAndCleansUp() {
        #expect(name("the big FILE.txt", [method(.changeCase) { $0.caseStyle = .title }]) == "The Big File.txt")
        #expect(name("abc.TXT", [method(.changeCase) { $0.caseStyle = .upper }]) == "ABC.TXT")
        #expect(name("My.Holiday_2024__final  cut.mov", [method(.cleanup)]) == "My Holiday 2024 final cut.mov")
    }

    @Test func buildsANameFromATemplate() {
        let date = Calendar.current.date(from: DateComponents(year: 2024, month: 3, day: 9))!
        let template = method(.template) { $0.template = "<Folder> <Year>-<Month>-<Day> <Inc Nr:010> <name>" }
        #expect(name("pic.heic", [template], at: 2, modified: date) == "Shelf 2024-03-09 012 pic.heic")
        let unknown = RenameEngine.name(for: RenameItem(path: "/a/b.txt"), at: 0, methods: [method(.template) { $0.template = "<Nope>" }])
        #expect(unknown.problem != nil)
    }

    @Test func runsMethodsInOrderAndSkipsDisabledOnes() {
        let clean = method(.cleanup)
        let upper = method(.changeCase) { $0.caseStyle = .upper }
        let off = method(.add) { $0.text = "zzz"; $0.isEnabled = false }
        #expect(name("a.b_c.txt", [clean, off, upper]) == "A B C.txt")
        // A folder has no extension: the dot is part of its name.
        #expect(name("v1.2 notes", [clean], directory: true) == "v1 2 notes")
    }

    @Test func rejectsNamesThatCannotBeUsed() {
        let item = RenameItem(path: "/a/abc.txt")
        #expect(RenameEngine.name(for: item, at: 0, methods: [method(.remove) { $0.count = 9 }]).problem != nil)
        #expect(RenameEngine.name(for: item, at: 0, methods: [method(.add) { $0.text = "a/b" }]).problem != nil)
        #expect(RenameEngine.name(for: item, at: 0, methods: [method(.add) { $0.text = "." }]).problem != nil)
    }

    @Test func previewFlagsDuplicatesAndTakenNames() {
        let items = [RenameItem(path: "/d/a1.txt"), RenameItem(path: "/d/a2.txt"), RenameItem(path: "/d/b.txt"), RenameItem(path: "/d/keep.txt")]
        let strip = method(.replace) { $0.find = #"\d"#; $0.replacement = ""; $0.useRegex = true }
        let toC = method(.replace) { $0.find = "b"; $0.replacement = "c" }
        let previews = RenameEngine.preview(items, methods: [strip, toC], action: .rename) { $0 == "/d/c.txt" }
        #expect(previews[0].problem == "和另一项重名")
        #expect(previews[1].problem == "和另一项重名")
        #expect(previews[2].target == "/d/c.txt")
        #expect(previews[2].problem == "已有同名文件，不会覆盖")
        #expect(!previews[3].isChanged)
        #expect(previews.filter(\.isRunnable).isEmpty)
    }

    @Test func previewAllowsCaseOnlyRenameAndTargetsTheDestinationFolder() {
        let item = RenameItem(path: "/d/readme.txt")
        let upper = method(.changeCase) { $0.caseStyle = .upper }
        // On a case-insensitive disk the new name "exists": it is the item itself.
        let renamed = RenameEngine.preview([item], methods: [upper], action: .rename) { _ in true }
        #expect(renamed[0].isRunnable)
        let moved = RenameEngine.preview([item], methods: [], action: .move(to: "/out")) { _ in false }
        #expect(moved[0].target == "/out/readme.txt")
        #expect(moved[0].isRunnable)
        #expect(RenameEngine.operation(for: moved[0], action: .copy(to: "/out")) == .copy(from: "/d/readme.txt", to: "/out/readme.txt"))
    }
}

@Suite struct BatchRenameOnDiskTests {
    @Test func aStoppedRunStartsNothingMore() async throws {
        let box = try Sandbox()
        try box.add("in/a.txt", "a")
        let store = JournalStore(directory: box.url("journal"))
        let (from, to, root) = (box.url("in/a.txt").path, box.url("in/b.txt").path, box.url("in").path)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            let step = Executor.Step(id: UUID(), operations: [.move(from: from, to: to)])
            return await Executor(store: store).run(steps: [step], root: root).results.count
        }
        #expect(await task.value == 0)
        #expect(FileManager.default.fileExists(atPath: box.url("in/a.txt").path))
    }

    @Test func undoGoesBackOneRunAtATimeAndOldRecordsGo() async throws {
        let box = try Sandbox()
        try box.add("in/a.txt", "a")
        let store = JournalStore(directory: box.url("journal"))
        func rename(_ from: String, _ to: String) async -> Journal {
            let step = Executor.Step(id: UUID(), operations: [.move(from: box.url("in/\(from)").path, to: box.url("in/\(to)").path)])
            return await Executor(store: store).run(steps: [step], root: box.url("in").path).journal
        }
        let first = await rename("a.txt", "b.txt")
        try await Task.sleep(for: .seconds(1.1))
        let second = await rename("b.txt", "c.txt")
        #expect(store.latest(pending: true)?.id == second.id)
        _ = Executor(store: store).undo(second)
        // The newest is undone: the one before it is next.
        #expect(store.latest(pending: true)?.id == first.id)
        #expect(store.latest()?.id == second.id)

        store.prune(keeping: 1)
        #expect(store.latest(pending: true) == nil)
        #expect(store.latest()?.id == second.id)
    }

    @Test func aUnitThatStopsHalfWayIsPutBack() async throws {
        let box = try Sandbox()
        try box.add("locked/Movie/a.mkv", "a")
        try box.add("other/b.txt", "b")
        let locked = box.url("locked").path
        chmod(locked, 0o555)
        defer { chmod(locked, 0o755) }
        let fine = Executor.Step(
            id: UUID(), operations: [.move(from: box.url("other/b.txt").path, to: box.url("other/c.txt").path)])
        let half = Executor.Step(
            id: UUID(),
            operations: [
                .move(from: box.url("locked/Movie/a.mkv").path, to: box.url("locked/Movie/Film.mkv").path),
                .move(from: box.url("locked/Movie").path, to: box.url("locked/Film").path),
            ])
        let run = await Executor(store: JournalStore(directory: box.url("journal"))).run(steps: [fine, half], root: locked)
        #expect(run.results[1].error != nil)
        #expect(run.results[1].warnings == ["这一项已经做了的改动都退回了"])
        #expect(FileManager.default.fileExists(atPath: box.url("locked/Movie/a.mkv").path))
        // The unit that went through is still on record, alone.
        #expect(run.journal.entries.map(\.path) == [box.url("other/c.txt").path])
    }

    @Test func aRefusedRenameSaysWhyBeforeTheName() async throws {
        let box = try Sandbox()
        try box.add("locked/Movie/a.mkv", "a")
        let locked = box.url("locked").path
        chmod(locked, 0o555)
        defer { chmod(locked, 0o755) }
        let step = Executor.Step(
            id: UUID(), operations: [.move(from: box.url("locked/Movie").path, to: box.url("locked/Film").path)])
        let run = await Executor(store: JournalStore(directory: box.url("journal"))).run(steps: [step], root: locked)
        let error = try #require(run.results.first?.error)
        #expect(error.hasPrefix("文件夹改名被拒绝"))
        #expect(error.hasSuffix("「Movie」"))
        #expect(run.journal.entries.isEmpty)
    }

    @Test func aBatchRunIsStillKnownAfterARelaunch() async throws {
        let box = try Sandbox()
        try box.add("in/a.txt", "a")
        let store = JournalStore(directory: box.url("journal"))
        let step = Executor.Step(id: UUID(), operations: [.move(from: box.url("in/a.txt").path, to: box.url("in/b.txt").path)])
        _ = await Executor(store: store).run(steps: [step], root: box.url("in").path, batch: true)
        #expect(store.latest()?.batch == true)
        // Each mode undoes only its own runs.
        #expect(store.latest(pending: true, batch: true) != nil)
        #expect(store.latest(pending: true, batch: false) == nil)

        let other = JournalStore(directory: box.url("journal2"))
        let back = Executor.Step(id: UUID(), operations: [.move(from: box.url("in/b.txt").path, to: box.url("in/a.txt").path)])
        _ = await Executor(store: other).run(steps: [back], root: box.url("in").path)
        #expect(other.latest()?.batch == nil)
    }

    @Test func renamesCopiesAndUndoesWithoutOverwriting() async throws {
        let box = try Sandbox()
        try box.add("in/IMG_1.jpg", "one")
        try box.add("in/IMG_2.jpg", "two")
        try box.add("out/Trip 2.jpg", "already here")
        let trashed = TrashLog()
        let executor = Executor(
            store: JournalStore(directory: box.url("journal")),
            trash: { url in
                trashed.add(url.lastPathComponent)
                try FileManager.default.removeItem(at: url)
            })

        var replace = RenameMethod(.replace)
        replace.find = "IMG_"
        replace.replacement = "Trip "
        let items = ["IMG_1.jpg", "IMG_2.jpg"].map { RenameItem(path: box.url("in/\($0)").path) }

        // Copy: the second one is taken at the destination and is held back by the preview.
        let copy = RenameAction.copy(to: box.url("out").path)
        let copies = RenameEngine.preview(items, methods: [replace], action: copy)
        #expect(copies.map(\.isRunnable) == [true, false])
        let copyRun = await executor.run(
            steps: copies.filter(\.isRunnable).map { Executor.Step(id: $0.id, operations: [RenameEngine.operation(for: $0, action: copy)]) },
            root: box.url("in").path)
        #expect(copyRun.results.allSatisfy { $0.error == nil })
        #expect(box.listing("out") == ["Trip 1.jpg", "Trip 2.jpg"])
        #expect(try String(contentsOf: box.url("out/Trip 2.jpg"), encoding: .utf8) == "already here")
        #expect(box.listing("in") == ["IMG_1.jpg", "IMG_2.jpg"])

        // Undo takes the copy away and leaves the originals.
        #expect(executor.undo(copyRun.journal).problems.isEmpty)
        #expect(box.listing("out") == ["Trip 2.jpg"])
        #expect(trashed.names == ["Trip 1.jpg"])

        // Rename in place, then undo puts the old names back.
        let renames = RenameEngine.preview(items, methods: [replace], action: .rename)
        let renameRun = await executor.run(
            steps: renames.map { Executor.Step(id: $0.id, operations: [RenameEngine.operation(for: $0, action: .rename)]) },
            root: box.url("in").path)
        #expect(box.listing("in") == ["Trip 1.jpg", "Trip 2.jpg"])
        #expect(executor.undo(renameRun.journal).problems.isEmpty)
        #expect(box.listing("in") == ["IMG_1.jpg", "IMG_2.jpg"])
    }
}

final class TrashLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func add(_ name: String) {
        lock.lock()
        stored.append(name)
        lock.unlock()
    }

    var names: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
