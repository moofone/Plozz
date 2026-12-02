import Foundation

public struct LiveTVGuideMatcher: Sendable {
    private let provider: LiveTVGuideProvider?
    private let aliasSet: LiveTVGuideAliasSet?

    public init(provider: LiveTVGuideProvider? = nil, aliasSet: LiveTVGuideAliasSet? = nil) {
        self.provider = provider
        self.aliasSet = aliasSet
    }

    public func match(
        channels: [LiveTVPrototypeChannel],
        guideChannels: [String: [String]],
        trustsGuideIDs: Bool = false,
        spellings: [String: [String]]? = nil,
        stations: LiveTVGuideStationIndex? = nil
    ) -> [String: [LiveTVPrototypeChannel]] {
        matching(
            channels: channels, guideChannels: guideChannels, trustsGuideIDs: trustsGuideIDs,
            spellings: spellings, stations: stations
        ).channelsByGuideID
    }

    /// `trustsGuideIDs` is for a lineup and guide published by the same provider account.
    /// There the guide ID is the provider's own key, so every channel carrying it gets the
    /// listings, whatever else is requested alongside it. A playlist paired with someone
    /// else's guide keeps the stricter rule: channels sharing an ID must also share a name.
    func matching(
        channels: [LiveTVPrototypeChannel],
        guideChannels: [String: [String]],
        overrides: [String: String] = [:],
        trustsGuideIDs: Bool = false,
        spellings preparedSpellings: [String: [String]]? = nil,
        stations preparedStations: LiveTVGuideStationIndex? = nil
    ) -> (channelsByGuideID: [String: [LiveTVPrototypeChannel]], assignments: [String: LiveTVGuideMatch]) {
        if trustsGuideIDs {
            var result: [String: [LiveTVPrototypeChannel]] = [:]
            var assignments: [String: LiveTVGuideMatch] = [:]
            // Providers are not consistent about letter case or stray spaces, and some
            // declare a station under two spellings with the listings under only one. A
            // channel is offered every spelling of its ID, its own first; the reader takes
            // the first that has listings.
            var spellings = preparedSpellings
            func stations(for guideID: String) -> [String] {
                if spellings == nil { spellings = Self.spellings(of: guideChannels) }
                let others = (spellings?[Self.foldedGuideID(guideID)] ?? []).filter { $0 != guideID }
                return (guideChannels[guideID] == nil ? [] : [guideID]) + others
            }
            // A row without a station of its own id is read by name and country, the same way for every country.
            var nameIndex = preparedStations
            var classifier = LiveTVLineupClassifier()
            for channel in channels {
                if let override = overrides[channel.id], guideChannels[override] != nil {
                    result[override, default: []].append(channel)
                    assignments[channel.id] = LiveTVGuideMatch(guideChannelID: override, method: .userConfirmed)
                    continue
                }
                let rowName = channel.guideName ?? channel.name
                // A time-shifted row (`ITV2 +1`) never takes the base station's schedule; only a station of its own shift serves it.
                let facts = LiveTVGuideStationIndex.RowFacts(name: rowName)
                if nameIndex == nil { nameIndex = LiveTVGuideStationIndex(guideChannels: guideChannels) }
                let names = nameIndex!
                // The country is read only for a row that needs it: a call sign, an unrelated id, or a name lookup.
                var knownCountry: String??
                func country() -> String? {
                    if let knownCountry { return knownCountry }
                    let found = LiveTVGuideStationIndex.country(of: channel, classifier: &classifier)
                    knownCountry = .some(found)
                    return found
                }
                let language = channel.languages.first(where: { $0.count == 2 })?.uppercased()
                let shifted = facts.shifted
                func assign(_ found: LiveTVGuideStationIndex.Resolution) {
                    result[found.id, default: []].append(channel)
                    assignments[channel.id] = LiveTVGuideMatch(guideChannelID: found.id, method: found.method)
                }
                // A call sign the row names beats the provider's id unless the id is the same station.
                let signAnswer: LiveTVGuideCallSignTable.Answer = shifted || facts.callSign == nil
                    ? .unknown : names.callSignAnswer(facts: facts, country: country())
                let signStations: [String] = { if case .station(let ids) = signAnswer { return ids } else { return [] } }()
                let signStation = signStations.first
                // A placeholder id (`TS`) is no id; an id of another region, channel number or market's call sign is not trusted.
                if let guideID = channel.guideID, !Self.foldedGuideID(guideID).isEmpty,
                   !LiveTVGuideStationIndex.isPlaceholderID(guideID),
                   !LiveTVGuideStationIndex.idContradictsName(id: guideID, facts: facts),
                   !LiveTVGuideStationIndex.idCallSignDiffers(id: guideID, facts: facts),
                   !LiveTVGuideStationIndex.idIsSiblingOfName(id: guideID, facts: facts),
                   !Self.idAndLabelsShareNoWordWithName(id: guideID, facts: facts, guideChannels: guideChannels, nameIsKnown: { nameIndex?.knowsName(facts) ?? false }),
                   signStation.map({ Self.foldedGuideID($0) == Self.foldedGuideID(guideID) }) ?? true,
                   !shifted || (LiveTVGuideStationIndex.isTimeShiftedStation(guideID)
                        && !LiveTVGuideStationIndex.idUnrelatedToName(id: guideID, facts: facts)) {
                    let ids = stations(for: guideID)
                    if let first = ids.first {
                        // An exact name of the row's own country beats an id that names something else (`SKY KIDS` carrying `CBeebies`).
                        if !shifted, LiveTVGuideStationIndex.idUnrelatedToName(id: guideID, facts: facts) {
                            if let named = names.resolution(facts: facts, country: country(), language: language, exactOnly: true),
                               Self.foldedGuideID(named.id) != Self.foldedGuideID(first) {
                                assign(named)
                                continue
                            }
                            // A bare call sign the guide has, or the row's name read in its own country, also beats an id that names something else.
                            if case .station(let signed) = names.freeCallSignAnswer(facts: facts, country: country()),
                               Self.foldedGuideID(signed[0]) != Self.foldedGuideID(first) {
                                assign(.init(id: signed[0], method: .displayName))
                                for other in signed.dropFirst() { result[other, default: []].append(channel) }
                                continue
                            }
                            if let named = names.resolution(facts: facts, country: country(), language: language), named.method == .displayName,
                               Self.foldedGuideID(named.id) != Self.foldedGuideID(first) {
                                assign(named)
                                continue
                            }
                        }
                        // Most ids are the row's own name: only an id that is not (or is another country's) is checked further.
                        let idIsName = LiveTVGuideStationIndex.idStemEqualsName(id: guideID, facts: facts)
                        if !shifted, !idIsName {
                            // The row's exact name is another station's own name (`ESPN HD` carrying `ESPNNews.us`): the id is a wrong id.
                            // An id that merely extends the name (`FUBO SPORTS` / `FuboSportsNetwork`) stays trusted.
                            if let named = names.resolution(facts: facts, country: country(), language: language),
                               Self.foldedGuideID(named.id) != Self.foldedGuideID(first),
                               !LiveTVGuideStationIndex.idExtendsNameWithLanguage(id: guideID, facts: facts),
                               Self.labelsShareNoWord(id: guideID, facts: facts, guideChannels: guideChannels) {
                                assign(named)
                                continue
                            }
                            if !LiveTVGuideStationIndex.idExtendsNameWithLanguage(id: guideID, facts: facts),
                               let named = names.resolution(facts: facts, country: country(), language: language, exactOnly: true),
                               Self.foldedGuideID(named.id) != Self.foldedGuideID(first) {
                                assign(named)
                                continue
                            }
                            // A row that names a call sign and no subchannel, and an id of another subchannel of that call sign (`WNBC HD` /
                            // `WNBC472`): the row and its id disagree, so neither is taken.
                            if case .station(let signed) = names.freeCallSignAnswer(facts: facts, country: country()),
                               Self.foldedGuideID(signed[0]) != Self.foldedGuideID(first),
                               LiveTVGuideStationIndex.idsShareCallSignBase(signed[0], first) {
                                continue
                            }
                        }
                        // The id is the row's own station of another country (`HLN.ca` for a US row) and the guide has the station in the row's
                        // country too: the row and its id disagree on the country, so neither is taken.
                        if !shifted, let idCountry = LiveTVGuideStationIndex.idCountry(guideID), let rowCountry = country(), idCountry != rowCountry,
                           let named = names.resolution(facts: facts, country: rowCountry, language: language),
                           LiveTVGuideStationIndex.idCountry(named.id) == rowCountry, LiveTVGuideStationIndex.idsShareStem(named.id, guideID) {
                            continue
                        }
                        if shifted, let own = names.feedResolutions(facts: facts, country: country()).first,
                           Self.foldedGuideID(own.id) != Self.foldedGuideID(first) {
                            assign(own)
                            continue
                        }
                        for id in ids { result[id, default: []].append(channel) }
                        assignments[channel.id] = LiveTVGuideMatch(
                            guideChannelID: first, method: guideChannels[guideID] == nil ? .idCase : .exactID)
                        continue
                    }
                }
                if let signStation {
                    assign(.init(id: signStation, method: .displayName))
                    // The station's other feeds of the same schedule (`@SD` after `@HD`): the reader takes the first with listings.
                    for other in signStations.dropFirst() { result[other, default: []].append(channel) }
                    continue
                }
                // The guide knows this call sign but not this subchannel or network: no name rule may overrule that.
                if signAnswer == .refused { continue }
                // A bare call sign the guide has (`KIRO 7 NEWS`): weaker evidence than a bracketed one, so it never overrules an id.
                switch names.freeCallSignAnswer(facts: facts, country: country()) {
                case .station(let ids):
                    assign(.init(id: ids[0], method: .displayName))
                    for other in ids.dropFirst() { result[other, default: []].append(channel) }
                    continue
                case .refused, .unknown: break
                }
                if let found = names.marketResolution(facts: facts, country: country()) { assign(found); continue }
                if LiveTVGuideStationIndex.isLocalWithoutCallSign(facts) { continue }
                // A name that reads as a station whose id is another call sign than the row names is a provider's mislabel, not a match.
                if let found = names.resolution(facts: facts, country: country(), language: language) {
                    if !LiveTVGuideStationIndex.idCallSignDiffers(id: found.id, facts: facts),
                       !LiveTVGuideStationIndex.idFeedContradictsDirection(id: found.id, facts: facts) { assign(found) }
                    continue
                }
                if let found = names.acronymResolution(name: rowName, facts: facts, country: country()) { assign(found); continue }
                if let found = names.feedResolutions(facts: facts, country: country()).first ?? names.regionResolution(facts: facts, country: country()) { assign(found) }
            }
            return (result, assignments)
        }
        let identities = channels.reduce(into: [String: LiveTVStreamIdentity]()) {
            $0[$1.id] = LiveTVStreamIdentity(url: $1.streamURL)
        }
        let allChannels = channels
        let channels = channels.filter { channel in
            if overrides[channel.id] != nil { return true }
            let identity = identities[channel.id]
            if let provider, let actual = identity?.provider, provider != actual { return false }
            if provider != nil, let region = identity?.region, region != "us" { return false }
            return true
        }
        let playlistIDs = Dictionary(
            grouping: channels.compactMap { channel in
                channel.guideID.map { ($0, channel) }
            },
            by: \.0
        )
        var result: [String: [LiveTVPrototypeChannel]] = [:]
        var assignments: [String: LiveTVGuideMatch] = [:]
        for channel in allChannels {
            if let id = overrides[channel.id], guideChannels[id] != nil {
                result[id, default: []].append(channel)
                assignments[channel.id] = LiveTVGuideMatch(guideChannelID: id, method: .userConfirmed)
            }
        }
        for channel in channels where assignments[channel.id] == nil && overrides[channel.id] == nil {
            if let id = channel.guideID, guideChannels[id] != nil,
               shareOneIdentity(playlistIDs[id]?.map(\.1) ?? []) {
                result[id, default: []].append(channel)
                assignments[channel.id] = LiveTVGuideMatch(guideChannelID: id, method: .exactID)
            }
        }
        for channel in channels {
            guard assignments[channel.id] == nil, overrides[channel.id] == nil else { continue }
            let identity = identities[channel.id]
            if let provider, identity?.provider == provider, let id = identity?.nativeID,
               guideChannels[id] != nil {
                result[id, default: []].append(channel)
                assignments[channel.id] = LiveTVGuideMatch(guideChannelID: id, method: .nativeID)
            }
        }

        for guideID in guideChannels.keys {
            if let exact = playlistIDs[guideID] {
                guard shareOneIdentity(exact.map(\.1)) else { continue }
                let available = exact.map(\.1).filter { assignments[$0.id] == nil && overrides[$0.id] == nil }
                result[guideID, default: []].append(contentsOf: available)
                for channel in available {
                    assignments[channel.id] = LiveTVGuideMatch(guideChannelID: guideID, method: .exactID)
                }
                continue
            }
            if provider == nil, aliasSet == .iptvOrgToEPGShareUS2Version1, let aliasID = verifiedAliases.first(where: {
                $0.value == guideID
            })?.key,
               let aliases = playlistIDs[aliasID] {
                let available = aliases.map(\.1).filter {
                    assignments[$0.id] == nil && overrides[$0.id] == nil && identities[$0.id]?.provider == nil
                }
                result[guideID, default: []].append(contentsOf: available)
                for channel in available {
                    assignments[channel.id] = LiveTVGuideMatch(guideChannelID: guideID, method: .verifiedAlias)
                }
            }
        }

        let matchedIDs = Set(result.values.flatMap { $0.map(\.id) })
        // Prepare station names only when the requested set needs name matching.
        let unmatched = channels.filter {
            let identity = identities[$0.id]
            return !matchedIDs.contains($0.id) && overrides[$0.id] == nil
                && identity?.nativeID == nil && identity?.provider == provider
        }
        guard !unmatched.isEmpty else { return (result.filter { !$0.value.isEmpty }, assignments) }
        let playlistNames = Dictionary(
            grouping: unmatched,
            by: { normalizedDisplayName($0.guideName ?? $0.name) }
        )
        var guideNames: [String: [(id: String, name: String)]] = [:]
        for (guideID, names) in guideChannels where result[guideID] == nil {
            for name in names {
                guideNames[normalizedDisplayName(name), default: []]
                    .append((guideID, name))
            }
        }

        var candidates: [String: [LiveTVPrototypeChannel]] = [:]
        for (normalized, playlistMatches) in playlistNames {
            guard !normalized.isEmpty, shareOneIdentity(playlistMatches),
                  let guideMatches = guideNames[normalized],
                  Set(guideMatches.map(\.id)).count == 1,
                  let guide = guideMatches.first,
                  playlistMatches.allSatisfy({ channel in
                      hasIndependentIdentityEvidence(channel: channel, guideID: guide.id, guideName: guide.name)
                          && sourceRegionsAreCompatible(channel.guideID, guide.id)
                          && affiliateCallSignsAreCompatible(
                              playlistID: channel.guideID, playlistName: channel.name,
                              guideID: guide.id, guideName: guide.name
                          )
                          && feedQualifiersAreCompatible(
                              playlistID: channel.guideID, playlistName: channel.name,
                              guideID: guide.id, guideName: guide.name
                          )
                  })
            else { continue }
            candidates[guide.id, default: []].append(contentsOf: playlistMatches)
        }
        for (guideID, channels) in candidates where shareOneIdentity(channels) {
            result[guideID] = channels.sorted { $0.id < $1.id }
            for channel in channels {
                assignments[channel.id] = LiveTVGuideMatch(
                    guideChannelID: guideID, method: provider == nil ? .displayName : .providerName
                )
            }
        }
        return (result.filter { !$0.value.isEmpty }, assignments)
    }

    /// Gives each matched channel the icon its guide declares for the matched guide channel.
    /// `guideFor` names the guide that supplies a channel's programmes; no matching rule is involved.
    static func channels(
        _ channels: [LiveTVPrototypeChannel],
        withGuideIconsFrom guideFor: (LiveTVPrototypeChannel) -> LiveTVGuideImport?
    ) -> [LiveTVPrototypeChannel] {
        channels.map { channel in
            guard let guide = guideFor(channel), !guide.guideIcons.isEmpty,
                  let guideID = guide.matches[channel.id]?.guideChannelID,
                  let icon = guide.guideIcons[guideID], icon != channel.guideLogoURL else { return channel }
            return LiveTVPrototypeChannel(
                id: channel.id, number: channel.number, name: channel.name, category: channel.category,
                symbol: channel.symbol, accent: channel.accent, source: channel.source,
                tagline: channel.tagline, logoURL: channel.logoURL, streamURL: channel.streamURL,
                logoNeedsDarkBackground: channel.logoNeedsDarkBackground, guideID: channel.guideID,
                guideName: channel.guideName, httpHeaders: channel.httpHeaders,
                playlistSourceID: channel.playlistSourceID, language: channel.language,
                country: channel.country, groups: channel.groups,
                plozzChannelMood: channel.plozzChannelMood, tags: channel.tags, eventSlot: channel.eventSlot,
                guideLogoURL: icon, loopTitle: channel.loopTitle
            )
        }
    }

    private func shareOneIdentity(_ channels: [LiveTVPrototypeChannel]) -> Bool {
        guard !channels.isEmpty else { return false }
        guard channels.count != 1 else { return true }
        guard let guideID = channels.first?.guideID, !guideID.isEmpty else { return false }
        func variantName(_ channel: LiveTVPrototypeChannel) -> String {
            normalizedDisplayName(channel.guideName ?? channel.name).replacingOccurrences(
                of: #"\s+(?:uhd|fhd|hd|sd)$"#, with: "", options: .regularExpression
            )
        }
        guard let first = channels.first else { return false }
        return channels.allSatisfy {
            $0.guideID == guideID && variantName($0) == variantName(first)
                && $0.country == first.country
        }
    }

    private func hasIndependentIdentityEvidence(
        channel: LiveTVPrototypeChannel, guideID: String, guideName: String
    ) -> Bool {
        if let callSign = affiliateCallSign(in: channel.guideID ?? ""),
           callSign == affiliateCallSign(in: guideID) { return true }
        if let region = sourceRegion(in: channel.guideID),
           region == sourceRegion(in: guideID),
           let playlistID = channel.guideID {
            func station(_ value: String) -> String {
                value.replacingOccurrences(
                    of: #"\.[A-Za-z]{2}(?:\d+)?(?:@.*)?$"#, with: "", options: .regularExpression
                ).lowercased().filter { $0.isLetter || $0.isNumber }
            }
            return !station(playlistID).isEmpty && station(playlistID) == station(guideID)
        }
        return false
    }

    /// Exact spellings win; alternatives are considered only if the reader found no rows.
    static func stationReads(
        matches: [String: [LiveTVPrototypeChannel]], trustsGuideIDs: Bool
    ) -> [(guideID: String, channels: [LiveTVPrototypeChannel])] {
        let stations = matches.keys.sorted()
        if trustsGuideIDs {
            return stations.map { id in (id, (matches[id] ?? []).filter { $0.guideID == id }) }
                + stations.map { id in (id, (matches[id] ?? []).filter { $0.guideID != id }) }
        }
        return stations.map { ($0, matches[$0] ?? []) }
    }

    /// Station IDs grouped by their folded form; callers that look up repeatedly keep it.
    static func spellings(of guideChannels: [String: [String]]) -> [String: [String]] {
        Dictionary(grouping: guideChannels.keys.sorted(), by: foldedGuideID)
    }

    /// An id that names nothing of the row and whose guide labels share no word with the row's name (`CTV VANCOUVER` carrying
    /// `TreehouseTV.ca`, labelled `Treehouse`) is a wrong id: the row is read by its name instead.
    static func idAndLabelsShareNoWordWithName(
        id: String, facts: LiveTVGuideStationIndex.RowFacts, guideChannels: [String: [String]], nameIsKnown: () -> Bool
    ) -> Bool {
        guard LiveTVGuideStationIndex.idUnrelatedToName(id: id, facts: facts) else { return false }
        // One word can be a lineup's short name for anything; two words that share nothing with the id's labels cannot.
        guard facts.words.count > 1 || nameIsKnown() else { return false }
        return labelsShareNoWord(id: id, facts: facts, guideChannels: guideChannels)
    }

    /// The id's labels in the guide hold no word of the row's name (generic words aside).
    static func labelsShareNoWord(id: String, facts: LiveTVGuideStationIndex.RowFacts, guideChannels: [String: [String]]) -> Bool {
        guard let labels = guideChannels[id], !labels.isEmpty else { return false }
        // A generic word (`canada`, `channel`) names no station: `H2 CANADA` shares only it with `History Canada East`.
        let generic = LiveTVGuideStationData.genericWords
        var rowWords = Set(facts.words.filter { $0.count > 1 && !$0.allSatisfy(\.isNumber) && !generic.contains($0) })
        // A name made of single letters (`T+E`, `E!`) is compared by them.
        if rowWords.isEmpty { rowWords = Set(facts.words.filter { !$0.allSatisfy(\.isNumber) && !generic.contains($0) }) }
        guard !rowWords.isEmpty else { return false }
        // `T+E` carrying `TPlusE`: the id's own name holds the row's words.
        if rowWords.isSubset(of: LiveTVGuideStationIndex.idNameWords(id)) { return false }
        let labelWords = Set(labels.flatMap { LiveTVGuideStationIndex.words(of: $0) }).subtracting(generic)
        return rowWords.isDisjoint(with: labelWords)
    }

    static func foldedGuideID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The same station names are normalised on every guide lookup; remember the answers.
    private static let normalizedNames = NormalizedNames()

    final class NormalizedNames: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]

        func value(for input: String, make: (String) -> String) -> String {
            lock.lock()
            if let value = values[input] { lock.unlock(); return value }
            lock.unlock()
            let value = make(input)
            lock.lock()
            if values.count < 200_000 { values[input] = value }
            lock.unlock()
            return value
        }
    }

    public func normalizedDisplayName(_ input: String) -> String {
        Self.normalizedNames.value(for: input, make: Self.normalize)
    }

    private static func normalize(_ input: String) -> String {
        let folded = input.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(
                of: #"\s*\[(?:not 24/7|geo-blocked|offline)\]\s*$"#,
                with: "", options: .regularExpression
            )
        let range = NSRange(folded.startIndex..., in: folded)
        let stripped: String
        if let expression = Self.qualitySuffix {
            stripped = expression.stringByReplacingMatches(
                in: folded, range: range, withTemplate: ""
            )
        } else {
            stripped = folded
        }
        return stripped.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static let regionPattern = try? NSRegularExpression(pattern: #"\.([A-Za-z]{2})(?:\d+)?(?:@|$)"#)
    private static let callSignPattern = try? NSRegularExpression(pattern: #"(?<![A-Z])([KW][A-Z]{3})(?![A-Z])"#)
    private static let qualitySuffix = try? NSRegularExpression(
        pattern: #"\s*\((?:2160p|1080p|720p|576p|480p|360p|240p|UHD|FHD|HD|SD)\)\s*$"#,
        options: [.caseInsensitive]
    )

    private let verifiedAliases: [String: String] = [
        "DareToDreamNetwork.us@SD": "3ABN.Dare.to.Dream.Network.us2",
        "3ABNEnglish.us@SD": "3ABN.us2",
        "3ABNKids.us@SD": "3ABN.Kids.Network.us2",
        "3ABNLatino.us@SD": "3ABN.Latino.Network.us2",
        "3ABNPraiseHimMusicNetwork.us@SD": "3ABN.Praise.Him.Music.us2",
        "3ABNProclaimNetwork.us@SD": "3ABN.Proclaim.Network.us2",
    ]

    private func sourceRegionsAreCompatible(_ playlistID: String?, _ guideID: String) -> Bool {
        guard let playlistRegion = sourceRegion(in: playlistID),
              let guideRegion = sourceRegion(in: guideID)
        else { return true }
        return playlistRegion == guideRegion
    }

    private func sourceRegion(in identifier: String?) -> String? {
        guard let identifier else { return nil }
        guard let expression = Self.regionPattern,
              let match = expression.firstMatch(
                in: identifier,
                range: NSRange(identifier.startIndex..., in: identifier)
              ),
              let range = Range(match.range(at: 1), in: identifier)
        else { return nil }
        return identifier[range].lowercased()
    }

    private func feedQualifiersAreCompatible(
        playlistID: String?,
        playlistName: String,
        guideID: String,
        guideName: String
    ) -> Bool {
        if let playlistID,
           feedQualifiers(in: playlistID) != feedQualifiers(in: guideID) {
            return false
        }
        let playlist = feedQualifiers(in: "\(playlistID ?? "") \(playlistName)")
        let guide = feedQualifiers(in: "\(guideID) \(guideName)")
        return playlist == guide
    }

    private func feedQualifiers(in text: String) -> Set<String> {
        let lower = text.lowercased()
        let words = ["east", "west", "pacific", "mountain", "central", "alaska", "hawaii"]
        var result = Set(words.filter { word in
            lower.range(
                of: #"(?<![a-z])\#(word)(?![a-z])"#,
                options: .regularExpression
            ) != nil
        })
        for offset in 1...3 where lower.contains("+\(offset)") {
            result.insert("+\(offset)")
        }
        return result
    }

    private func affiliateCallSignsAreCompatible(
        playlistID: String?,
        playlistName: String,
        guideID: String,
        guideName: String
    ) -> Bool {
        let playlist = affiliateCallSign(in: "\(playlistID ?? "") \(playlistName)")
        let guide = affiliateCallSign(in: "\(guideID) \(guideName)")
        switch (playlist, guide) {
        case (nil, nil):
            return true
        case let (playlist?, guide?):
            return playlist == guide
        default:
            return false
        }
    }

    private func affiliateCallSign(in text: String) -> String? {
        let upper = text.uppercased()
        guard let expression = Self.callSignPattern,
              let match = expression.firstMatch(
                in: upper,
                range: NSRange(upper.startIndex..., in: upper)
              ),
              let range = Range(match.range(at: 1), in: upper)
        else { return nil }
        return String(upper[range])
    }
}

/// Opt-in, versioned aliases for one verified playlist/guide pair. Generic user
/// playlists never inherit aliases merely because a station name resembles one.
public enum LiveTVGuideAliasSet: Equatable, Sendable {
    case iptvOrgToEPGShareUS2Version1
}
