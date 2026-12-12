import Foundation

/// Scan snapshot → plan, for one unit at a time. Nothing here changes the disk.
public struct Organizer: Sendable {
    private let provider: MetadataProvider
    private let exists: @Sendable (String) -> Bool

    public init(
        provider: MetadataProvider,
        exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.provider = provider
        self.exists = exists
    }

    /// The plan for a unit before any lookup: finished units are settled without the network.
    public static func initialPlan(_ unit: MediaUnit) -> UnitPlan {
        UnitPlan(unit: unit, status: Planner.isOrganized(unit) ? .done : .pending, targetPath: nil)
    }

    /// Matches the unit and builds its plan.
    /// - Parameter choice: a candidate the user picked; skips matching and counts as confirmed.
    public func resolve(_ unit: MediaUnit, choice: Candidate? = nil, candidates: [Candidate] = []) async -> UnitPlan {
        // A show that is already in order only lacks optional artwork: when the lookup
        // finds nothing or fails, it stays done instead of asking for attention.
        let settled = unit.kind == .show && Planner.isSettled(unit)
        do {
            var match = MatchResult(best: choice, candidates: candidates, confident: true)
            if choice == nil {
                guard !unit.query.title.isEmpty else {
                    return UnitPlan(unit: unit, status: .unmatched, notes: ["文件名里没有可识别的片名"])
                }
                match = try await Matcher.match(unit.query, kind: unit.kind, provider: provider)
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

    public func search(_ query: String, kind: MediaKind) async throws -> [Candidate] {
        try await provider.search(query, year: nil, kind: kind)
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
