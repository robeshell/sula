import Foundation

/// Where titles, details and episode names come from. TMDB in the app; a fake in tests.
public protocol MetadataProvider: Sendable {
    func search(_ query: String, year: Int?, kind: MediaKind) async throws -> [Candidate]
    func details(id: Int, kind: MediaKind) async throws -> TitleDetails
    func episodes(showID: Int, season: Int) async throws -> [EpisodeInfo]
}

public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum TMDBError: Error, LocalizedError, Equatable {
    case invalidKey
    case rateLimited
    case http(Int)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidKey: "TMDB 密钥无效"
        case .rateLimited: "TMDB 请求过于频繁，请稍后再试"
        case .http(let code): "TMDB 返回错误 \(code)"
        case .network(let message): "无法连接 TMDB：\(message)"
        }
    }
}

public struct TMDBClient: MetadataProvider {
    private let key: String
    private let language: String
    private let transport: HTTPTransport

    /// - Parameter key: a v3 API key or a v4 read access token; both are accepted.
    public init(key: String, language: String = "zh-CN", transport: HTTPTransport? = nil) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = language
        self.transport = transport ?? Self.defaultTransport
    }

    /// Repeated lookups of the same title are answered from the on-disk URL cache.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 64 << 20)
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    private static let defaultTransport: HTTPTransport = { request in
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw TMDBError.network("响应无效") }
            return (data, http)
        } catch let error as TMDBError {
            throw error
        } catch {
            throw TMDBError.network(error.localizedDescription)
        }
    }

    // MARK: - MetadataProvider

    public func search(_ query: String, year: Int?, kind: MediaKind) async throws -> [Candidate] {
        var items = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "include_adult", value: "false")]
        if let year {
            items.append(URLQueryItem(name: kind == .movie ? "year" : "first_air_date_year", value: String(year)))
        }
        let page: SearchPage = try await get(kind == .movie ? "search/movie" : "search/tv", items)
        return page.results.map { item in
            Candidate(
                id: item.id, kind: kind, title: item.title ?? item.name ?? "",
                originalTitle: item.original_title ?? item.original_name ?? "",
                year: Self.year(item.release_date ?? item.first_air_date), overview: item.overview ?? "",
                posterPath: item.poster_path)
        }
    }

    public func details(id: Int, kind: MediaKind) async throws -> TitleDetails {
        let path = kind == .movie ? "movie/\(id)" : "tv/\(id)"
        let raw: DetailsPayload = try await get(path, [URLQueryItem(name: "append_to_response", value: "external_ids")])
        let date = raw.release_date ?? raw.first_air_date
        let companies = (kind == .movie ? raw.production_companies : raw.networks) ?? raw.production_companies ?? []
        var details = TitleDetails(
            tmdbID: raw.id, imdbID: (raw.imdb_id ?? raw.external_ids?.imdb_id).flatMap { $0.isEmpty ? nil : $0 },
            kind: kind, title: raw.title ?? raw.name ?? "",
            originalTitle: raw.original_title ?? raw.original_name ?? "", year: Self.year(date),
            overview: raw.overview ?? "", tagline: raw.tagline ?? "", rating: raw.vote_average,
            votes: raw.vote_count, genres: (raw.genres ?? []).map(\.name), studios: companies.map(\.name),
            premiered: date.flatMap { $0.isEmpty ? nil : $0 }, posterURL: Self.image(raw.poster_path),
            backdropURL: Self.image(raw.backdrop_path))
        details.seasons = Dictionary((raw.seasons ?? []).map { ($0.season_number, $0.episode_count ?? 0) }) { a, _ in a }
        return details
    }

    public func episodes(showID: Int, season: Int) async throws -> [EpisodeInfo] {
        let raw: SeasonPayload = try await get("tv/\(showID)/season/\(season)", [])
        let poster = Self.image(raw.poster_path)
        return (raw.episodes ?? []).map {
            EpisodeInfo(
                season: season, episode: $0.episode_number, title: $0.name ?? "",
                stillURL: Self.image($0.still_path), seasonPosterURL: poster)
        }
    }

    // MARK: - HTTP

    private func get<T: Decodable>(_ path: String, _ items: [URLQueryItem]) async throws -> T {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(path)")!
        var query = items + [URLQueryItem(name: "language", value: language)]
        // A v4 token is a JWT and goes in the header; a v3 key is only accepted as a parameter.
        let isToken = key.hasPrefix("eyJ")
        if !isToken { query.append(URLQueryItem(name: "api_key", value: key)) }
        components.queryItems = query
        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if isToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        var attempt = 0
        while true {
            let (data, response) = try await transport(request)
            switch response.statusCode {
            case 200:
                return try JSONDecoder().decode(T.self, from: data)
            case 401:
                throw TMDBError.invalidKey
            case 429 where attempt < 2:
                attempt += 1
                try await Task.sleep(for: .seconds(attempt))
            case 429:
                throw TMDBError.rateLimited
            default:
                throw TMDBError.http(response.statusCode)
            }
        }
    }

    private static func year(_ date: String?) -> Int? {
        date.flatMap { Int($0.prefix(4)) }
    }

    private static func image(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/original\(path)")
    }

    // MARK: - Payloads

    private struct SearchPage: Decodable {
        var results: [SearchItem]
    }

    private struct SearchItem: Decodable {
        var id: Int
        var title: String?
        var name: String?
        var original_title: String?
        var original_name: String?
        var release_date: String?
        var first_air_date: String?
        var overview: String?
        var poster_path: String?
    }

    private struct Named: Decodable {
        var name: String
    }

    private struct ExternalIDs: Decodable {
        var imdb_id: String?
    }

    private struct DetailsPayload: Decodable {
        var id: Int
        var imdb_id: String?
        var title: String?
        var name: String?
        var original_title: String?
        var original_name: String?
        var release_date: String?
        var first_air_date: String?
        var overview: String?
        var tagline: String?
        var vote_average: Double?
        var vote_count: Int?
        var genres: [Named]?
        var production_companies: [Named]?
        var networks: [Named]?
        var poster_path: String?
        var backdrop_path: String?
        var external_ids: ExternalIDs?
        var seasons: [SeasonSummary]?
    }

    private struct SeasonSummary: Decodable {
        var season_number: Int
        var episode_count: Int?
    }

    private struct SeasonPayload: Decodable {
        var poster_path: String?
        var episodes: [EpisodePayload]?
    }

    private struct EpisodePayload: Decodable {
        var episode_number: Int
        var name: String?
        var still_path: String?
    }
}
