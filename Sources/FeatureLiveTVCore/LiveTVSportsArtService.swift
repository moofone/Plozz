#if DEBUG
import Foundation

/// Art for one sports event channel: the league badge and the crests of the teams found.
/// Debug builds only, and only with the launch argument `-PlozzLiveTVSportsArt thesportsdb`.
public struct LiveTVSportsArt: Equatable, Sendable {
    public let leagueBadge: URL?
    /// Crests for the teams that were found, in the order the channel names them. At most two.
    public let crests: [URL]

    public var isEmpty: Bool { leagueBadge == nil && crests.isEmpty }
}

/// At most `limit` requests in any rolling `window`, waiting when the window is full.
actor LiveTVRollingWindowLimiter {
    private let limit: Int
    private let window: TimeInterval
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var sent: [Date] = []

    init(
        limit: Int = 28, window: TimeInterval = 60, now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.limit = limit
        self.window = window
        self.now = now
        self.sleep = sleep
    }

    func acquire() async {
        while true {
            let current = now()
            sent.removeAll { current.timeIntervalSince($0) >= window }
            if sent.count < limit {
                sent.append(current)
                return
            }
            if Task.isCancelled { return }
            await sleep(max(window - current.timeIntervalSince(sent[0]), 0.01))
        }
    }
}

/// Finds league badges and team crests on TheSportsDB's free tier (public key `123`) for
/// league-tagged event channels. Every answer, including "not found", is kept permanently,
/// so a league or team name is requested once. Requests share one limiter kept under the
/// free limit of 30 per minute; on HTTP 429 it waits 60 s and retries once.
public actor LiveTVSportsArtService {
    public typealias Fetch = @Sendable (URL) async throws -> (Data, Int)

    static let launchArgument = "-PlozzLiveTVSportsArt"
    private static let baseURL = "https://www.thesportsdb.com/api/v1/json/123"

    /// The shared service, or `nil` unless the launch argument turns it on.
    public static let shared: LiveTVSportsArtService? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: launchArgument), index + 1 < arguments.count,
              arguments[index + 1] == "thesportsdb" else { return nil }
        return LiveTVSportsArtService(fileURL: defaultFileURL())
    }()

    private struct Cache: Codable {
        static let version = 1
        var version = Cache.version
        /// League raw value to badge URL; "" records that none was found.
        var leagues: [String: String] = [:]
        /// "league|normalised team" to crest URL; "" records that none was found.
        var teams: [String: String] = [:]
    }

    private let fileURL: URL
    private let fetch: Fetch
    private let limiter: LiveTVRollingWindowLimiter
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var cache: Cache

    init(
        fileURL: URL,
        fetch: @escaping Fetch = { url in
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        },
        limiter: LiveTVRollingWindowLimiter = LiveTVRollingWindowLimiter(),
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.fileURL = fileURL
        self.fetch = fetch
        self.limiter = limiter
        self.sleep = sleep
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(Cache.self, from: data), stored.version == Cache.version {
            cache = stored
        } else {
            cache = Cache()
        }
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Plozz", isDirectory: true)
            .appendingPathComponent("LiveTVSportsArt", isDirectory: true)
            .appendingPathComponent("thesportsdb.json")
    }

    /// Art for the event, requesting only what is not cached yet.
    public func art(for event: LiveTVSportsEvent) async -> LiveTVSportsArt {
        let badge = await leagueBadge(event.league)
        var crests: [URL] = []
        for name in event.teams.prefix(2) {
            if Task.isCancelled { break }
            if let crest = await teamCrest(name, league: event.league) { crests.append(crest) }
        }
        return LiveTVSportsArt(leagueBadge: badge, crests: crests)
    }

    // MARK: League

    /// TheSportsDB league IDs: MLS 4346, NBA 4387, WNBA 4516, UEFA CL 4480, NFL 4391, NHL 4380, MLB 4424, UEFA EL 4481.
    /// `nil` for the leagues added in round 2: their TheSportsDB IDs were not verified, so they get no crests.
    static func leagueID(_ league: LiveTVSportsLeague) -> Int? {
        switch league {
        case .mls: 4346
        case .nba: 4387
        case .wnba: 4516
        case .uefaChampionsLeague: 4480
        case .nfl: 4391
        case .nhl: 4380
        case .mlb: 4424
        case .uefaEuropaLeague: 4481
        case .cfl, .ncaab, .ncaaf, .wta: nil
        }
    }

    private func leagueBadge(_ league: LiveTVSportsLeague) async -> URL? {
        if let stored = cache.leagues[league.rawValue] { return Self.imageURL(stored) }
        guard let id = Self.leagueID(league), let json = await get("lookupleague.php?id=\(id)") else { return nil }
        let badge = ((json["leagues"] as? [[String: Any]])?.first?["strBadge"] as? String) ?? ""
        cache.leagues[league.rawValue] = badge
        save()
        return Self.imageURL(badge)
    }

    // MARK: Teams

    private func teamCrest(_ written: String, league: LiveTVSportsLeague) async -> URL? {
        guard let fullName = Self.fullTeamName(written, league: league) else { return nil }
        let key = "\(league.rawValue)|\(LiveTVSportsArtService.normalize(fullName))"
        if let stored = cache.teams[key] { return Self.imageURL(stored) }
        let query = fullName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? fullName
        guard let json = await get("searchteams.php?t=\(query)") else { return nil }
        let teams = (json["teams"] as? [[String: Any]]) ?? []
        let crest = teams.first { Self.accepts($0, fullName: fullName, league: league) }?["strBadge"] as? String ?? ""
        cache.teams[key] = crest
        save()
        return Self.imageURL(crest)
    }

    /// A team counts only when its name matches and its league agrees with the tag. UEFA
    /// clubs play in domestic leagues, so for UEFA any soccer club with that exact name counts.
    static func accepts(_ team: [String: Any], fullName: String, league: LiveTVSportsLeague) -> Bool {
        guard let name = team["strTeam"] as? String, normalize(name) == normalize(fullName),
              let badge = team["strBadge"] as? String, !badge.isEmpty else { return false }
        switch league {
        case .uefaChampionsLeague, .uefaEuropaLeague:
            return (team["strSport"] as? String) == "Soccer"
        default:
            return leagueID(league).map { (team["idLeague"] as? String) == String($0) } ?? false
        }
    }

    /// The full club name to search for. UEFA names are used as written. In the other leagues a
    /// city-only name needs the league's alias table, and an ambiguous city stays unmatched.
    static func fullTeamName(_ written: String, league: LiveTVSportsLeague) -> String? {
        let trimmed = written.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        switch league {
        case .uefaChampionsLeague, .uefaEuropaLeague:
            return trimmed
        default:
            let table = aliases(for: league)
            if let name = table[normalize(trimmed)] { return name }
            return table.values.contains { normalize($0) == normalize(trimmed) } ? trimmed : nil
        }
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }

    // MARK: Requests

    /// `nil` when TheSportsDB could not answer, so nothing is cached and the name is asked again later.
    private func get(_ path: String) async -> [String: Any]? {
        guard let url = URL(string: "\(Self.baseURL)/\(path)") else { return nil }
        for attempt in 0..<2 {
            if Task.isCancelled { return nil }
            await limiter.acquire()
            guard let (data, status) = try? await fetch(url) else { return nil }
            if status == 429 {
                if attempt == 0 { await sleep(60); continue }
                return nil
            }
            guard status == 200 else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        return nil
    }

    /// The 250 px variant of a TheSportsDB image, not the original.
    private static func imageURL(_ stored: String) -> URL? {
        guard stored.hasPrefix("https://"), !stored.hasSuffix("/small") else {
            return stored.isEmpty ? nil : URL(string: stored)
        }
        return URL(string: stored + "/small")
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cache).write(to: fileURL, options: .atomic)
        } catch {
            return
        }
    }
}
#endif
