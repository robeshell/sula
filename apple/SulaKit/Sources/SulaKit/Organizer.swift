import Foundation

/// Scan snapshot → plan, for one unit at a time. Nothing here changes the disk.
public struct Organizer: Sendable {
    private let provider: MetadataProvider
    private let advisor: Advisor?
    private let exists: @Sendable (String) -> Bool
    private let scan: @Sendable (String) -> DirNode?
    private let volume: @Sendable (String) -> String?
    private let localID: @Sendable (MediaUnit) -> Int?

    /// - Parameter scan: reads a folder outside the picked ones: an existing folder of a
    ///   show that new episodes would join.
    /// - Parameter localID: the TMDB id an organized folder's own NFO names.
    /// - Parameter volume: which disk a path is on; files are never moved between disks.
    public init(
        provider: MetadataProvider,
        advisor: Advisor? = nil,
        exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        scan: @escaping @Sendable (String) -> DirNode? = { try? Scanner.scan(URL(fileURLWithPath: $0)) },
        volume: @escaping @Sendable (String) -> String? = { path in
            (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
                .map { "\($0)" }
        },
        localID: @escaping @Sendable (MediaUnit) -> Int? = { LocalInfoReader.read($0)?.tmdbID }
    ) {
        self.localID = localID
        self.provider = provider
        self.advisor = advisor
        self.exists = exists
        self.scan = scan
        self.volume = volume
    }

    /// The plan for a unit before any lookup: finished units are settled without the network.
    public static func initialPlan(_ unit: MediaUnit) -> UnitPlan {
        UnitPlan(unit: unit, status: Planner.isOrganized(unit) ? .done : .pending, targetPath: nil)
    }

    /// Matches the unit and builds its plan.
    /// - Parameter choice: a candidate the user picked; skips matching and counts as confirmed.
    /// - Parameter confirmed: false when the choice is a suggestion the user has not approved yet.
    public func resolve(
        _ unit: MediaUnit, choice: Candidate? = nil, candidates: [Candidate] = [], confirmed: Bool = true,
        refresh: Bool = false
    ) async -> UnitPlan {
        var unit = unit
        if let choice, choice.kind != unit.kind {
            // The user (or the agent) picked a title of the other kind: organize it as that kind.
            guard let other = Classifier.reclassified(unit, as: choice.kind) else {
                let wanted = choice.kind == .show ? "剧集" : "电影"
                return UnitPlan(
                    unit: unit, status: .conflict("这里的文件没法按\(wanted)整理"), match: choice, candidates: candidates)
            }
            unit = other
        }
        // A show that is already in order only lacks optional artwork: when the lookup
        // finds nothing or fails, it stays done instead of asking for attention.
        let settled = unit.kind == .show && Planner.isSettled(unit)
        do {
            var match = MatchResult(best: choice, candidates: candidates, confident: confirmed)
            // An organized folder says which title it is in its NFO: that id is taken
            // over a search by name, which could land on another title.
            var known: TitleDetails?
            if choice == nil, Planner.isSettled(unit), let id = localID(unit),
                let details = try? await provider.details(id: id, kind: unit.kind)
            {
                known = details
                let own = Candidate(
                    id: details.tmdbID, kind: unit.kind, title: details.title, originalTitle: details.originalTitle,
                    year: details.year, overview: details.overview)
                match = MatchResult(best: own, candidates: [own], confident: true)
            }
            if choice == nil, known == nil {
                guard !unit.query.title.isEmpty else {
                    return UnitPlan(unit: unit, status: .unmatched, notes: ["文件名里没有可识别的片名"])
                }
                match = try await Matcher.match(unit.query, kind: unit.kind, provider: provider)
                // Nothing under this kind: the rules may have misread a show as a movie or
                // the reverse. A find under the other kind is offered, never taken for granted.
                if match.best == nil, !settled,
                    let other = Classifier.reclassified(unit, as: unit.kind == .movie ? .show : .movie)
                {
                    let second = try await Matcher.match(other.query, kind: other.kind, provider: provider)
                    if second.best != nil {
                        unit = other
                        match = MatchResult(best: second.best, candidates: second.candidates, confident: false)
                    }
                }
            }
            guard let best = match.best else {
                return UnitPlan(unit: unit, status: settled ? .done : .unmatched)
            }

            let details: TitleDetails
            if let known { details = known } else { details = try await provider.details(id: best.id, kind: unit.kind) }
            var notes: [String] = []
            var episodes: [EpisodeInfo] = []
            var seasonsMissing = false
            var renumbered = false
            if unit.kind == .show, !settled, !unit.keepLayout {
                let before = unit.videos
                unit.videos = AbsoluteNumbering.renumber(unit.videos, seasons: details.seasons)
                renumbered = unit.videos != before
            }
            // A loose episode joins its show's folder beside it, or a new one.
            var base = unit
            var joins = false
            if unit.kind == .show, unit.looseFile != nil {
                let gathered = gather([unit], details: details)
                if let blocked = gathered.blocked {
                    return UnitPlan(unit: unit, status: .conflict(blocked), match: best, candidates: match.candidates)
                }
                base = gathered.unit
                notes += gathered.notes
                joins = !gathered.unit.isNew
            }
            if unit.kind == .show {
                let found = await self.episodes(of: base, showID: best.id)
                episodes = found.episodes
                if !settled && !unit.keepLayout {
                    notes += found.missing.map(Self.missingSeasonNote)
                    seasonsMissing = !found.missing.isEmpty
                }
            }

            // Organizing again: the old NFO and artwork go to the Trash first, and the plan
            // is made as if they were not there, so they are written anew, never overwritten.
            let stale = refresh ? Planner.metadata(in: unit) : []
            var planned = base
            if !stale.isEmpty { planned.node = Self.without(Set(stale), unit.node) }
            var result = Planner.plan(planned, details: details, episodes: episodes, exists: exists)
            if result.conflict == nil, !stale.isEmpty {
                result.operations = stale.map { .trash($0) } + result.operations
                result.notes.append("旧的 NFO 和图片共 \(stale.count) 个会移到废纸篓，再重新写入")
            }
            let status: UnitPlan.Status
            if let conflict = result.conflict {
                status = .conflict(conflict)
            } else if result.operations.isEmpty {
                status = .done
            } else {
                // A season the title does not have on TMDB says the match may be the wrong one,
                // and numbers counted across the run are a guess from TMDB's season lengths:
                // both wait for the user, until the user picks the title themselves.
                // Moving a file into a folder that is already there waits for the user too.
                let looksOff = seasonsMissing || renumbered
                status = match.confident && !joins && (choice != nil || !looksOff) ? .ready : .uncertain
            }
            var plan = UnitPlan(
                unit: unit, status: status, match: best, candidates: match.candidates,
                operations: result.operations, notes: (notes + result.notes).sorted(), targetPath: result.targetPath)
            plan.guessed = choice == nil && !match.confident
            return plan
        } catch {
            if settled, !refresh { return UnitPlan(unit: unit, status: .done, notes: ["没有取到季海报和分集剧照"]) }
            return UnitPlan(unit: unit, status: .failed(error.localizedDescription), candidates: candidates)
        }
    }

    private static func without(_ paths: Set<String>, _ node: DirNode) -> DirNode {
        var out = node
        out.files = node.files.filter { !paths.contains(PathUtil.join(node.path, $0.name)) }
        out.dirs = node.dirs.map { without(paths, $0) }
        return out
    }

    public var hasAdvisor: Bool { advisor != nil }

    /// Asks the agent about a unit the rules could not settle. The agent only names a
    /// title: the lookup, the plan and the confirmation stay here and with the user, so
    /// the result is never better than "uncertain".
    public func advise(_ plan: UnitPlan) async -> UnitPlan {
        guard let advisor, plan.wantsAdvice else { return plan }
        var plan = plan
        do {
            var advice = try await advisor.advise(AdviceRequest(plan))
            plan.advice = advice
            var candidates = plan.candidates
            var pick = advice.tmdbID.flatMap { id in candidates.first { $0.id == id } }
            if pick == nil, !advice.title.isEmpty {
                let query = ParsedName(title: advice.title, year: advice.year)
                let found = try await Matcher.match(query, kind: plan.unit.kind, provider: provider)
                candidates += found.candidates.filter { new in !candidates.contains { $0.id == new.id } }
                // A title that fits several entries is not a pick: the agent named no
                // candidate, so the first search result would be the app's guess, not its.
                if found.confident {
                    pick = found.best
                } else {
                    plan.candidates = Array(candidates.prefix(12))
                }
            }
            guard let pick else { return plan }
            advice.pickedMatch = true
            if pick.id == plan.match?.id, !plan.operations.isEmpty {
                plan.advice = advice
                return plan
            }
            var suggested: UnitPlan
            if plan.mergedFrom.isEmpty {
                suggested = await resolve(plan.unit, choice: pick, candidates: Array(candidates.prefix(12)), confirmed: false)
            } else {
                // Another title for several things at once: they are gathered anew, since
                // the show's own folder may be a different one.
                guard var again = await rematch(plan, choice: pick) else { return plan }
                again.candidates = Array(candidates.prefix(12))
                suggested = again
            }
            if case .failed = suggested.status { return plan }
            suggested.advice = advice
            return suggested
        } catch is CancellationError {
            return plan
        } catch {
            plan.advice = Advice(reason: error.localizedDescription, isError: true)
            return plan
        }
    }

    /// Searches films and shows together, the unit's own kind first: when the rules got
    /// the kind wrong, the right title is still there to pick.
    public func search(_ query: String, kind: MediaKind) async throws -> [Candidate] {
        let otherKind: MediaKind = kind == .movie ? .show : .movie
        async let same = provider.search(query, year: nil, kind: kind)
        async let other = provider.search(query, year: nil, kind: otherKind)
        let first = try await same
        // The other kind is a bonus: its failure does not hide what was found.
        return Array(first.prefix(6)) + ((try? await other) ?? []).prefix(6)
    }

    /// The episode lists for every season the unit's files are in, and the seasons TMDB
    /// gave none for.
    private func episodes(of unit: MediaUnit, showID: Int) async -> (episodes: [EpisodeInfo], missing: [Int]) {
        let seasons = Set(unit.videos.compactMap { $0.episode == nil ? nil : $0.season }).sorted()
        var episodes: [EpisodeInfo] = []
        var missing: [Int] = []
        await withTaskGroup(of: (Int, [EpisodeInfo]?).self) { group in
            for season in seasons {
                group.addTask { (season, try? await provider.episodes(showID: showID, season: season)) }
            }
            for await (season, found) in group {
                if let found { episodes += found } else { missing.append(season) }
            }
        }
        return (episodes, missing.sorted())
    }

    private static func missingSeasonNote(_ season: Int) -> String {
        season == 0 ? "特别篇的分集标题没有取到，文件名里不带标题" : "第 \(season) 季的分集标题没有取到，文件名里不带标题"
    }

    // MARK: - Merging

    /// Shows to merge: plans from different folders that matched the same title. A single
    /// plan counts too when a folder of its show already sits where it would go, so the
    /// new episodes can join it. Folders on another disk than the group's first stay out.
    public func mergeGroups(_ plans: [UnitPlan], keepApart: Set<UUID> = []) -> [[UnitPlan]] {
        var groups: [Int: [UnitPlan]] = [:]
        var order: [Int] = []
        for plan in plans where plan.unit.kind == .show && !keepApart.contains(plan.id) {
            guard let match = plan.match, match.kind == .show else { continue }
            switch plan.status {
            case .pending, .unmatched, .failed: continue
            default: break
            }
            if let first = groups[match.id]?.first {
                let disks = (volume(first.unit.node.path), volume(plan.unit.node.path))
                if let a = disks.0, let b = disks.1, a != b { continue }
            } else {
                order.append(match.id)
            }
            groups[match.id, default: []].append(plan)
        }
        return order.compactMap { id in
            guard let group = groups[id] else { return nil }
            if group.count > 1 { return group }
            let plan = group[0]
            guard plan.mergedFrom.isEmpty, case .conflict = plan.status, let target = plan.targetPath,
                !PathUtil.same(target, plan.unit.node.path), exists(target)
            else { return nil }
            return group
        }
    }

    /// One plan that gathers a group's episodes into a single show folder: a member
    /// already named for the show, else an existing folder of it beside the first member,
    /// else the member with the most episodes. Never more than "uncertain": moving files
    /// between folders is the user's to confirm.
    /// A merged plan under another title: its members gathered again for that show.
    /// Keeps the plan's identity, so it replaces the card it came from.
    public func rematch(_ plan: UnitPlan, choice: Candidate) async -> UnitPlan? {
        guard choice.kind == .show, !plan.mergedFrom.isEmpty else { return nil }
        let members = plan.mergedFrom.map { member -> UnitPlan in
            var member = member
            member.match = choice
            member.guessed = false
            return member
        }
        return await merge(members, id: plan.id)
    }

    public func merge(_ group: [UnitPlan], id: UUID = UUID()) async -> UnitPlan? {
        let members = group.flatMap { $0.mergedFrom.isEmpty ? [$0] : $0.mergedFrom }
        guard let match = group.first?.match, match.kind == .show else { return nil }
        do {
            let details = try await provider.details(id: match.id, kind: .show)
            let units = members.map(\.unit)
            guard !units.isEmpty else { return nil }

            let gathered = gather(units, details: details, id: id)
            if let blocked = gathered.blocked {
                var plan = UnitPlan(
                    unit: gathered.unit, status: .conflict(blocked), match: match, candidates: group.first?.candidates ?? [])
                plan.mergedFrom = members
                return members.count > 1 ? plan : nil
            }
            guard !gathered.unit.parts.isEmpty else { return nil }
            let merged = gathered.unit
            var notes = gathered.notes
            let found = await episodes(of: merged, showID: match.id)
            let result = Planner.plan(merged, details: details, episodes: found.episodes, exists: exists)

            if units.count > 1 {
                notes.append("把 \(units.count) 项合成一部剧：" + units.map { PathUtil.name($0.path) }.joined(separator: "、"))
            }
            let status: UnitPlan.Status
            if let conflict = result.conflict {
                status = .conflict(conflict)
            } else {
                status = result.operations.isEmpty ? .done : .uncertain
            }
            var plan = UnitPlan(
                unit: merged, status: status, match: match, candidates: group.first?.candidates ?? [],
                operations: result.operations,
                notes: notes + (found.missing.map(Self.missingSeasonNote) + result.notes).sorted(),
                targetPath: result.targetPath)
            plan.mergedFrom = members
            // One sure member settles the title for the rest.
            plan.guessed = members.allSatisfy(\.guessed)
            return plan
        } catch {
            return nil
        }
    }

    /// One show unit out of several of the same title: a folder already named for the
    /// show, else an existing folder of it where the first one sits, else the folder with
    /// the most episodes; the rest move into it. Loose episode files have no folder to
    /// offer, so with nothing else there the show's folder is a new one.
    private func gather(
        _ units: [MediaUnit], details: TitleDetails, id: UUID = UUID()
    ) -> (unit: MediaUnit, notes: [String], blocked: String?) {
        let name = Naming.folderName(title: details.title, year: details.year)
        let first = units[0]
        let home = first.looseFile != nil ? first.node.path : PathUtil.parent(first.node.path)
        let target = PathUtil.join(home, name)
        let folders = units.filter { $0.looseFile == nil }
        var notes: [String] = []
        var blocked: String?
        var kept: Set<String> = []
        var primary: MediaUnit
        if let named = folders.first(where: { PathUtil.sameIgnoringCase($0.node.name, name) }) {
            primary = named
        } else if !folders.contains(where: { PathUtil.same($0.node.path, target) }), exists(target) {
            if let node = scan(target) {
                primary = Classifier.showUnit(node, isRoot: false)
                notes.append("并入已有的「\(name)」")
                // What is already in order there stays as it is named.
                kept = Set(primary.videos.filter { Naming.rxOrganizedEpisode.isMatch(PathUtil.splitExtension($0.name).stem) }.map(\.path))
            } else {
                // The folder is there but cannot be listed: joining it blind could collide.
                primary = folders.max(by: { $0.videos.count < $1.videos.count }) ?? first
                blocked = "已有的「\(name)」读不出来，没法把这几集补进去。把它一起拖进来，或在系统设置的「隐私与安全性」里允许 Sula 访问这个位置"
            }
        } else if let biggest = folders.max(by: { $0.videos.count < $1.videos.count }) {
            primary = biggest
        } else {
            primary = MediaUnit(
                id: UUID(), kind: .show, node: DirNode(path: target), looseFile: nil, videos: [], query: first.query,
                keepLayout: false, isScanRoot: false)
            primary.isNew = true
        }
        // Loose files of one shared folder are one part: its files are looked up by folder.
        var parts: [DirNode] = []
        var shared: [String: Int] = [:]
        for unit in units where unit.id != primary.id {
            guard unit.looseFile != nil else {
                parts.append(unit.node)
                continue
            }
            if let index = shared[unit.node.path] {
                let known = Set(parts[index].files.map(\.name))
                parts[index].files += unit.node.files.filter { !known.contains($0.name) }
            } else {
                shared[unit.node.path] = parts.count
                parts.append(unit.node)
            }
        }
        let others = units.filter { $0.id != primary.id }
        var merged = MediaUnit(
            id: id, kind: .show, node: primary.node, looseFile: nil,
            videos: AbsoluteNumbering.renumber(primary.videos + others.flatMap(\.videos), seasons: details.seasons),
            query: primary.query, keepLayout: false, isScanRoot: primary.isScanRoot, parts: parts)
        merged.isNew = primary.isNew
        merged.sharedDirs = Set(shared.keys)
        merged.keptVideos = kept
        return (merged, notes, blocked)
    }

    /// Two units that would land on the same path cannot both run; every one after the
    /// first is marked as a conflict.
    public static func flagDuplicateTargets(_ plans: inout [UnitPlan]) {
        var seen = Set<String>()
        for index in plans.indices where plans[index].isExecutable {
            guard let target = plans[index].targetPath else { continue }
            let key = target.precomposedStringWithCanonicalMapping.lowercased()
            if !seen.insert(key).inserted {
                plans[index].status = .conflict("和另一项整理到了同一个位置")
            }
        }
    }
}
