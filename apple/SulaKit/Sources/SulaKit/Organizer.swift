import Foundation

/// Scan snapshot → plan, for one unit at a time. Nothing here changes the disk.
public struct Organizer: Sendable {
    private let provider: MetadataProvider
    private let advisor: Advisor?
    private let exists: @Sendable (String) -> Bool

    public init(
        provider: MetadataProvider,
        advisor: Advisor? = nil,
        exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.provider = provider
        self.advisor = advisor
        self.exists = exists
    }

    /// The plan for a unit before any lookup: finished units are settled without the network.
    public static func initialPlan(_ unit: MediaUnit) -> UnitPlan {
        UnitPlan(unit: unit, status: Planner.isOrganized(unit) ? .done : .pending, targetPath: nil)
    }

    /// Matches the unit and builds its plan.
    /// - Parameter choice: a candidate the user picked; skips matching and counts as confirmed.
    /// - Parameter confirmed: false when the choice is a suggestion the user has not approved yet.
    public func resolve(
        _ unit: MediaUnit, choice: Candidate? = nil, candidates: [Candidate] = [], confirmed: Bool = true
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
            if choice == nil {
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

            let details = try await provider.details(id: best.id, kind: unit.kind)
            var notes: [String] = []
            var episodes: [EpisodeInfo] = []
            if unit.kind == .show {
                let seasons = Set(unit.videos.compactMap { $0.episode == nil ? nil : $0.season }).sorted()
                await withTaskGroup(of: (Int, [EpisodeInfo]?).self) { group in
                    for season in seasons {
                        group.addTask { (season, try? await provider.episodes(showID: best.id, season: season)) }
                    }
                    for await (season, found) in group {
                        if let found {
                            episodes += found
                        } else if !settled && !unit.keepLayout {
                            notes.append("第 \(season) 季的分集标题没有取到，文件名里不带标题")
                        }
                    }
                }
            }

            let result = Planner.plan(unit, details: details, episodes: episodes, exists: exists)
            let status: UnitPlan.Status
            if let conflict = result.conflict {
                status = .conflict(conflict)
            } else if result.operations.isEmpty {
                status = .done
            } else {
                status = match.confident ? .ready : .uncertain
            }
            return UnitPlan(
                unit: unit, status: status, match: best, candidates: match.candidates,
                operations: result.operations, notes: (notes + result.notes).sorted(), targetPath: result.targetPath)
        } catch {
            if settled { return UnitPlan(unit: unit, status: .done, notes: ["没有取到季海报和分集剧照"]) }
            return UnitPlan(unit: unit, status: .failed(error.localizedDescription), candidates: candidates)
        }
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
                pick = found.best
                candidates += found.candidates.filter { new in !candidates.contains { $0.id == new.id } }
            }
            guard let pick else { return plan }
            advice.pickedMatch = true
            if pick.id == plan.match?.id, !plan.operations.isEmpty {
                plan.advice = advice
                return plan
            }
            var suggested = await resolve(plan.unit, choice: pick, candidates: Array(candidates.prefix(12)), confirmed: false)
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
