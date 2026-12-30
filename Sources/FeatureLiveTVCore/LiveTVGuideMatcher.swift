import Foundation

public struct LiveTVGuideMatcher: Sendable {
    private let provider: LiveTVGuideProvider?
    private let aliasSet: LiveTVGuideAliasSet?
    private let stationDirectory: IPTVOrgStationDirectory

    public init(
        provider: LiveTVGuideProvider? = nil, aliasSet: LiveTVGuideAliasSet? = nil,
        stationDirectory: IPTVOrgStationDirectory = .shared
    ) {
        self.provider = provider
        self.aliasSet = aliasSet
        self.stationDirectory = stationDirectory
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
            for channel in channels where assignments[channel.id] == nil {
                if let override = overrides[channel.id], guideChannels[override] != nil {
                    result[override, default: []].append(channel)
                    assignments[channel.id] = LiveTVGuideMatch(guideChannelID: override, method: .userConfirmed)
                    continue
                }
                let rowName = channel.guideName ?? channel.name
                // A time-shifted row (`ITV2 +1`) never takes the base station's schedule; only a station of its own shift serves it.
                let facts = LiveTVGuideStationIndex.RowFacts(name: rowName, groups: channel.categories)
                let shifted = facts.shifted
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
                func assign(_ found: LiveTVGuideStationIndex.Resolution) {
                    let ids = stations(for: found.id)
                    for id in ids.isEmpty ? [found.id] : ids { result[id, default: []].append(channel) }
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
                   signStation.map({ Self.foldedGuideID($0) == Self.foldedGuideID(guideID) }) ?? true,
                   !shifted || LiveTVGuideStationIndex.isTimeShiftedStation(guideID) {
                    let ids = stations(for: guideID)
                    if let first = ids.first {
                        // An exact name of the row's own country beats an id that names something else (`SKY KIDS` carrying `CBeebies`).
                        if !shifted, LiveTVGuideStationIndex.idUnrelatedToName(id: guideID, facts: facts),
                           let named = names.resolution(facts: facts, country: country(), language: language, exactOnly: true),
                           Self.foldedGuideID(named.id) != Self.foldedGuideID(first) {
                            assign(named)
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
                // A call-sign-less US local affiliate naming a single network and unambiguous city (`US: ABC 7 HD [BUFFALO]`).
                switch names.localMarketAnswer(facts: facts, country: country()) {
                case .station(let ids):
                    assign(.init(id: ids[0], method: .displayName))
                    for other in ids.dropFirst() { result[other, default: []].append(channel) }
                    continue
                case .refused: continue
                case .unknown: break
                }
                if LiveTVGuideStationIndex.isLocalWithoutCallSign(facts) { continue }
                if let found = names.resolution(facts: facts, country: country(), language: language) { assign(found) }
            }
            // The station snapshot only after every provider-id and name/call-sign decision, under the same safeguards.
            assignStations(channels: channels, guideChannels: guideChannels, overrides: overrides,
                           identities: [:], spellings: spellings, result: &result, assignments: &assignments)
            // Stem-only fallback when the playlist omits `@feed` and the guide has one non-`@Art`, non-shifted generic feed.
            assignUniqueBaseStations(channels: channels, guideChannels: guideChannels, overrides: overrides,
                                     result: &result, assignments: &assignments)
            return (result.filter { !$0.value.isEmpty }, assignments)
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

        // A broadcast station may be the ID's stem or a network's explicit affiliate.
        // Use that identity only within its country, never a network or city-name guess.
        if provider == nil {
            let stations = Dictionary(grouping: guideChannels.keys.compactMap { id in
                broadcastStation(in: id).map { ($0, id) }
            }, by: \.0)
            for channel in channels where assignments[channel.id] == nil && overrides[channel.id] == nil {
                guard identities[channel.id]?.provider == nil,
                      let playlistID = channel.guideID,
                      let station = broadcastStation(in: playlistID),
                      playlistID.split(separator: "@").last?.replacingOccurrences(of: "-", with: "") == station.callSign,
                      channel.name.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" })
                          .contains(where: { $0.replacingOccurrences(of: "-", with: "") == station.callSign }),
                      channel.name.range(of: #"\+\s*\d"#, options: .regularExpression) == nil,
                      let candidates = stations[station], candidates.count == 1,
                      let guideID = candidates.first?.1,
                      channel.country == nil || channel.country?.lowercased() == station.country,
                      shareOneIdentity(playlistIDs[playlistID]?.map(\.1) ?? []),
                      feedQualifiersAreCompatible(
                          playlistID: playlistID, playlistName: channel.name,
                          guideID: guideID, guideName: (guideChannels[guideID] ?? []).joined(separator: " "),
                          broadcastCallSign: station.callSign
                      ) else { continue }
                result[guideID, default: []].append(channel)
                assignments[channel.id] = LiveTVGuideMatch(guideChannelID: guideID, method: .nativeID)
            }
        }

        let matchedIDs = Set(result.values.flatMap { $0.map(\.id) })
        // Prepare station names only when the requested set needs name matching.
        let unmatched = channels.filter {
            let identity = identities[$0.id]
            return !matchedIDs.contains($0.id) && overrides[$0.id] == nil
                && identity?.nativeID == nil && identity?.provider == provider
        }
        guard !unmatched.isEmpty else {
            assignStations(channels: channels, guideChannels: guideChannels, overrides: overrides,
                           identities: identities, result: &result, assignments: &assignments)
            return (result.filter { !$0.value.isEmpty }, assignments)
        }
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
        assignStations(channels: channels, guideChannels: guideChannels, overrides: overrides,
                       identities: identities, result: &result, assignments: &assignments)
        return (result.filter { !$0.value.isEmpty }, assignments)
    }

    /// The bundled iptv-org identity, after every id, alias and name rule: a row still without a station takes the guide
    /// station of its own iptv-org id (that feed's id, or the channel id when the row names no feed and the guide has one
    /// spelling of it), else the station the iptv-org guide mapping names for the row's provider.
    private func assignStations(
        channels: [LiveTVPrototypeChannel], guideChannels: [String: [String]], overrides: [String: String],
        identities: [String: LiveTVStreamIdentity], spellings preparedSpellings: [String: [String]]? = nil,
        result: inout [String: [LiveTVPrototypeChannel]], assignments: inout [String: LiveTVGuideMatch]
    ) {
        let pending = channels.filter { assignments[$0.id] == nil && overrides[$0.id] == nil }
        guard !pending.isEmpty else { return }
        let guideSpellings = preparedSpellings ?? Self.spellings(of: guideChannels)
        let taken = Set(result.filter { !$0.value.isEmpty }.keys)
        for channel in pending {
            // A row whose own id the guide carries was already judged by the id safeguards; a refusal stands.
            if let own = channel.guideID, !(guideSpellings[Self.foldedGuideID(own)] ?? []).isEmpty { continue }
            guard let station = stationDirectory.stationID(for: channel) else { continue }
            let exact = guideSpellings[Self.foldedGuideID(station.rawValue)] ?? []
            let channelOnly = station.feedID == nil ? (guideSpellings[Self.foldedGuideID(station.channelID)] ?? []) : []
            var guideID = exact.first(where: { $0 == station.rawValue }) ?? exact.first
                ?? (channelOnly.count == 1 ? channelOnly.first : nil)
            if guideID == nil,
               let streamProvider = (identities[channel.id] ?? LiveTVStreamIdentity(url: channel.streamURL)).provider ?? provider,
               let mapped = stationDirectory.guideID(for: station, provider: streamProvider) {
                let spellings = guideSpellings[Self.foldedGuideID(mapped)] ?? []
                guideID = spellings.first(where: { $0 == mapped }) ?? spellings.first
            }
            // The snapshot never overrules the matcher's id safeguards: an id the row's name contradicts (a sibling
            // tail, another number, another call sign) stays untrusted, however iptv-org spells it.
            let facts = LiveTVGuideStationIndex.RowFacts(name: channel.guideName ?? channel.name, groups: channel.categories)
            if let guideID, LiveTVGuideStationIndex.idContradictsName(id: guideID, facts: facts)
                || LiveTVGuideStationIndex.idCallSignDiffers(id: guideID, facts: facts)
                || LiveTVGuideStationIndex.idIsSiblingOfName(id: guideID, facts: facts)
                || (facts.shifted && !LiveTVGuideStationIndex.isTimeShiftedStation(guideID)) { continue }
            // A station another row already reads by its own id or name keeps that row's identity rule.
            guard let guideID, !taken.contains(guideID) || result[guideID]?.contains(where: {
                stationDirectory.stationID(for: $0)?.channelID.lowercased() == station.channelID.lowercased()
            }) == true else { continue }
            result[guideID, default: []].append(channel)
            assignments[channel.id] = LiveTVGuideMatch(guideChannelID: guideID, method: .iptvOrg)
        }
    }

    /// Strictly after every existing rule: when a row's `guideID` omits `@feed` and exact lookup missed, match a unique
    /// non-`@Art` guide station whose base ID before `@` equals `guideID` case-insensitively with a generic, matching-shift
    /// feed qualifier and passing the matcher's ID safeguards.
    private func assignUniqueBaseStations(
        channels: [LiveTVPrototypeChannel], guideChannels: [String: [String]], overrides: [String: String],
        result: inout [String: [LiveTVPrototypeChannel]], assignments: inout [String: LiveTVGuideMatch]
    ) {
        let pending = channels.filter {
            guard assignments[$0.id] == nil, overrides[$0.id] == nil,
                  let guideID = $0.guideID, !Self.foldedGuideID(guideID).isEmpty,
                  !guideID.contains("@"), !LiveTVGuideStationIndex.isPlaceholderID(guideID) else { return false }
            return true
        }
        guard !pending.isEmpty else { return }
        var byBaseID: [String: [String]] = [:]
        for id in guideChannels.keys.sorted() where id.contains("@") && !Self.isArtFeedID(id) {
            byBaseID[Self.baseGuideID(id), default: []].append(id)
        }
        guard !byBaseID.isEmpty else { return }
        for channel in pending {
            guard let guideID = channel.guideID else { continue }
            let candidates = byBaseID[Self.foldedGuideID(guideID)] ?? []
            guard candidates.count == 1, let targetID = candidates.first else { continue }
            guard let feed = LiveTVGuideStationIndex.feedWord(of: targetID),
                  LiveTVGuideStationData.genericFeedWords.contains(feed) else { continue }
            let facts = LiveTVGuideStationIndex.RowFacts(name: channel.guideName ?? channel.name, groups: channel.categories)
            guard !LiveTVGuideStationIndex.idContradictsName(id: targetID, facts: facts),
                  !LiveTVGuideStationIndex.idCallSignDiffers(id: targetID, facts: facts),
                  !LiveTVGuideStationIndex.idIsSiblingOfName(id: targetID, facts: facts),
                  facts.shifted == LiveTVGuideStationIndex.isTimeShiftedStation(targetID) else { continue }
            result[targetID, default: []].append(channel)
            assignments[channel.id] = LiveTVGuideMatch(guideChannelID: targetID, method: .idCase)
        }
    }

    /// Artwork only: a numbered affiliate can share the network's own logo but never its listings.
    /// Require the guide to supply the same image for the network and at least two distinct affiliates.
    func channelIcons(
        channels: [LiveTVPrototypeChannel], names: [String: [String]], icons: [String: URL], trustsGuideIDs: Bool
    ) throws -> [String: URL] {
        let matches = matching(channels: channels, guideChannels: names, trustsGuideIDs: trustsGuideIDs)
        var result = matches.assignments.compactMapValues { icons[$0.guideChannelID] }
        // Different schedules may still have one unambiguous logo. Never infer a programme
        // assignment from this index, and keep numbers, '+' and language words significant.
        func artworkKey(_ title: String) -> String? {
            let primary = LiveTVTMDbLogoMatcher.primaryKey(title)
            let key = LiveTVGuideStationIndex.words(of: primary.replacingOccurrences(of: "+", with: " plus ")).joined()
            guard key.count >= 2, key.contains(where: \.isLetter),
                  !LiveTVGuideStationData.genericCategoryWords.contains(key),
                  !(key.count == 2 && LiveTVGuideStationData.ambiguousShortArtworkKeys.contains(key)) else { return nil }
            return key
        }
        var titles: [String: Set<URL>] = [:]
        var titleKeysByCountry: [String: Set<String>] = [:]
        var hqTitles: [String: Set<URL>] = [:]
        var globalTitles: [String: Set<URL>] = [:]
        var iconsByBaseID: [String: [String]] = [:]
        var brands: [String: Set<URL>] = [:]
        var affiliates: [String: [URL: Set<String>]] = [:]
        var regional = LiveTVRegionalArtwork()
        var markets = LiveTVMarketAffiliate.Index()
        var declaredBrands: [URL: Set<String>] = [:]
        for (id, url) in icons {
            if id.contains("@") {
                iconsByBaseID[Self.baseGuideID(id), default: []].append(id)
            }
            let stem = LiveTVGuideStationIndex.stem(of: id)
            guard let country = stem.country, let key = LiveTVGuideStationIndex.key(of: stem.name) else { continue }
            let hqCountry = LiveTVGuideStationIndex.hqCountry(of: id)
            if country == "US" { markets.add(stem: stem.name, names: names[id] ?? [], icon: url) }
            for label in [stem.name] + (names[id] ?? []) {
                if let title = artworkKey(label) {
                    titles[country + title, default: []].insert(url)
                    titleKeysByCountry[country, default: []].insert(title)
                    if let hqCountry, hqCountry != country {
                        hqTitles[hqCountry + title, default: []].insert(url)
                    }
                    if Self.isEligibleForGlobalTitle(label, artworkKey: title) {
                        globalTitles[title, default: []].insert(url)
                    }
                }
            }
            // Count identifiable brands, not opaque station identifiers or the individual
            // call signs sharing a national logo. Local station IDs often include dial numbers.
            if let network = LiveTVCallSignData.networks[key] {
                brands[country + network, default: []].insert(url)
                declaredBrands[url, default: []].insert(network)
            } else if LiveTVGuideStationIndex.callSign(ofStem: key) == nil,
                      names[id]?.contains(where: { artworkKey($0) == key }) == true {
                declaredBrands[url, default: []].insert(key)
            }
            for name in names[id] ?? [] {
                if country == "CA" { regional.addCanadianLabel(name, icon: url) }
                guard let sign = LiveTVCallSignData.callSign(inDisplayName: name),
                      let open = name.firstIndex(where: { $0 == "(" || $0 == "[" }),
                      let label = LiveTVGuideStationIndex.key(of: String(name[..<open])),
                      let network = LiveTVCallSignData.networks[label] else { continue }
                if country == "US", sign.full == sign.base,
                   LiveTVCallSignData.callSign(ofStationID: stem.name.lowercased())?.full == sign.full {
                    regional.addAffiliate(network: network, sign: sign.full, icon: url)
                }
                affiliates[country + network, default: [:]][url, default: []].insert(sign.base)
            }
        }
        var classifier = LiveTVLineupClassifier()
        var marketAffiliates = Set<String>()
        var ambiguousDomestic = Set<String>()
        var resolvedCountry: [String: String] = [:]
        for row in channels where result[row.id] == nil {
            try Task.checkCancellation()
            if let affiliate = LiveTVMarketAffiliate(row.name) {
                marketAffiliates.insert(row.id)
                if row.eventSlot == nil, let icon = markets.icon(for: affiliate),
                   (declaredBrands[icon] ?? []).isSubset(of: [affiliate.network]) {
                    result[row.id] = icon
                }
                continue
            }
            guard let country = LiveTVGuideStationIndex.country(of: row, classifier: &classifier) else { continue }
            resolvedCountry[row.id] = country
            let label = row.name
            if let title = artworkKey(label), let candidates = titles[country + title] {
                if candidates.count == 1 { result[row.id] = candidates.first } else { ambiguousDomestic.insert(row.id) }
                continue
            }
            guard row.eventSlot == nil, row.symbol != "radio", !label.contains("#") else { continue }
            let facts = LiveTVGuideStationIndex.RowFacts(name: label, groups: row.categories)
            guard !facts.shifted, !facts.repeatsGroupWord, facts.words.count >= 2 else { continue }
            if country == "CA", let icon = regional.canadianIcon(for: label) {
                result[row.id] = icon
                continue
            }
            guard !facts.words.dropFirst(2).contains(where: { $0.first?.isNumber == true }),
                  !facts.words.contains(where: LiveTVGuideStationData.genericCategoryWords.contains),
                  let network = LiveTVCallSignData.networks[facts.words[0]],
                  let number = Int(facts.words[1]), (1...99).contains(number),
                  LiveTVCallSignData.networks(inWords: facts.words).count == 1 else { continue }
            if country == "US", let sign = facts.callSign, sign.full == sign.base,
               let local = regional.affiliateIcon(network: network, sign: sign.full) {
                result[row.id] = local
                continue
            }
            let key = country + network
            guard let urls = brands[key], urls.count == 1, let icon = urls.first,
                  let signs = affiliates[key]?[icon], signs.count >= 2 else { continue }
            if let sign = facts.callSign {
                guard sign.full == sign.base, signs.contains(sign.base) else { continue }
            }
            result[row.id] = icon
        }
        // Secondary artwork-only fallbacks run strictly after every domestic match and never alter an existing result.
        for row in channels where result[row.id] == nil && !marketAffiliates.contains(row.id) {
            try Task.checkCancellation()
            // A2: stem-only guide ID when playlist omits `@feed` (including `@Art` for artwork only).
            if let guideID = row.guideID, !Self.foldedGuideID(guideID).isEmpty,
               !guideID.contains("@"), !LiveTVGuideStationIndex.isPlaceholderID(guideID),
               let candidates = iconsByBaseID[Self.foldedGuideID(guideID)], candidates.count == 1,
               let targetID = candidates.first {
                let facts = LiveTVGuideStationIndex.RowFacts(name: row.guideName ?? row.name, groups: row.categories)
                if !LiveTVGuideStationIndex.idContradictsName(id: targetID, facts: facts),
                   !LiveTVGuideStationIndex.idCallSignDiffers(id: targetID, facts: facts),
                   !LiveTVGuideStationIndex.idIsSiblingOfName(id: targetID, facts: facts),
                   facts.shifted == LiveTVGuideStationIndex.isTimeShiftedStation(targetID),
                   let icon = icons[targetID] {
                    result[row.id] = icon
                    continue
                }
            }
            guard !ambiguousDomestic.contains(row.id),
                  row.eventSlot == nil, row.symbol != "radio", !row.name.contains("#") else { continue }
            let title = artworkKey(row.name)
            // A1: HQ country before `@feed` remapping (e.g. `.us@UK` remains eligible for `US` artwork).
            if let country = resolvedCountry[row.id], let title,
               let candidates = hqTitles[country + title], candidates.count == 1 {
                result[row.id] = candidates.first
                continue
            }
            // A6: UK regional `+1` fallback stripping UK regional descriptors before `+1`.
            if resolvedCountry[row.id] == "GB", let plus1Key = Self.ukRegionalPlus1ArtworkKey(row.name),
               let candidates = titles["GB" + plus1Key], candidates.count == 1 {
                result[row.id] = candidates.first
                continue
            }
            // A3: cross-country exact-title fallback for unambiguous non-generic titles when the destination country
            // has no prefix-related sub-brand station (e.g. UK `Spark TV` must not cross into US beside `Spark TV Light & Love`).
            if let title, Self.isEligibleForGlobalTitle(row.name, artworkKey: title),
               !(resolvedCountry[row.id].flatMap { titleKeysByCountry[$0]?.contains { $0.hasPrefix(title) && $0 != title } } ?? false),
               let candidates = globalTitles[title], candidates.count == 1 {
                result[row.id] = candidates.first
            }
        }
        return result.filter { (declaredBrands[$0.value]?.count ?? 0) < LiveTVLogoPlaceholders.minimumBrandKeys }
    }

    /// Rejects short and generic collapsed brand keys (e.g. `"HARD"`, `"ONE TV"`) from cross-country exact-title fallback.
    private static func isEligibleForGlobalTitle(_ label: String, artworkKey: String) -> Bool {
        guard artworkKey.count >= 4 else { return false }
        let collapsed = LiveTVTMDbLogoMatcher.collapsedKey(LiveTVTMDbLogoMatcher.primaryKey(label))
        return collapsed.count >= 5 && !LiveTVTMDbLogoMatcher.genericBrandWords.contains(collapsed)
    }

    private static let ukRegionalPlus1Words: Set<String> = [
        "south", "east", "north", "west", "london", "midlands", "scotland", "ulster", "wales", "and"
    ]

    private static func ukRegionalPlus1ArtworkKey(_ label: String) -> String? {
        let primary = LiveTVTMDbLogoMatcher.primaryKey(label)
        let words = LiveTVGuideStationIndex.words(of: primary.replacingOccurrences(of: "+", with: " plus "))
        guard words.count >= 4, words.suffix(2) == ["plus", "1"] else { return nil }
        var base = Array(words.dropLast(2))
        var strippedRegion = false
        while base.count > 1, let last = base.last, ukRegionalPlus1Words.contains(last) {
            if last != "and" { strippedRegion = true }
            base.removeLast()
        }
        guard strippedRegion, !base.isEmpty else { return nil }
        let key = (base + ["plus", "1"]).joined()
        guard key.count >= 5, key.contains(where: \.isLetter) else { return nil }
        return key
    }

    /// Gives each matched channel the icon its guide declares for the matched guide channel.
    /// `guideFor` names the guide that supplies a channel's programmes; no matching rule is involved.
    static func channels(
        _ channels: [LiveTVPrototypeChannel],
        withGuideIconsFrom guideFor: (LiveTVPrototypeChannel) -> LiveTVGuideImport?
    ) -> [LiveTVPrototypeChannel] {
        // Copy only when a channel gains an icon: an unchanged lineup keeps its storage, so comparing it later is immediate.
        var result: [LiveTVPrototypeChannel]?
        for (index, channel) in channels.enumerated() {
            guard let guide = guideFor(channel), !guide.guideIcons.isEmpty,
                  let guideID = guide.matches[channel.id]?.guideChannelID,
                  let icon = guide.guideIcons[guideID], icon != channel.guideLogoURL else { continue }
            if result == nil { result = channels }
            result?[index] = LiveTVPrototypeChannel(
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
        return result ?? channels
    }

    private struct BroadcastStation: Hashable {
        let country: String
        let callSign: String
    }

    private static let broadcastID = try? NSRegularExpression(
        pattern: #"^([A-Za-z0-9-]+)\.([A-Za-z]{2})(?:@([A-Za-z0-9-]+))?$"#
    )
    private static let broadcastCallSign = try? NSRegularExpression(
        pattern: #"^(?:[KW][A-Z]{3}(?:-?(?:DT|TV))?|C[A-Z]{2,4}-?(?:DT|TV))$"#
    )

    private func broadcastStation(in identifier: String) -> BroadcastStation? {
        guard let expression = Self.broadcastID,
              let match = expression.firstMatch(in: identifier, range: NSRange(identifier.startIndex..., in: identifier)),
              let stemRange = Range(match.range(at: 1), in: identifier),
              let countryRange = Range(match.range(at: 2), in: identifier) else { return nil }
        let stem = String(identifier[stemRange]).uppercased()
        let suffix = Range(match.range(at: 3), in: identifier).map { String(identifier[$0]).uppercased() }
        func callSign(_ value: String) -> String? {
            guard Self.broadcastCallSign?.firstMatch(
                in: value, range: NSRange(value.startIndex..., in: value)
            ) != nil else { return nil }
            return value.replacingOccurrences(of: "-", with: "")
        }
        let stemStation = callSign(stem)
        let suffixStation = suffix.flatMap(callSign)
        let station: String
        if let suffixStation {
            guard stemStation == nil || stemStation == suffixStation else { return nil }
            station = suffixStation
        } else if let stemStation {
            // An unknown suffix could be a language, territory, relay or shifted feed.
            guard suffix == nil || suffix.map(Self.resolutionQualifiers.contains) == true else { return nil }
            station = stemStation
        } else { return nil }
        return BroadcastStation(country: identifier[countryRange].lowercased(), callSign: station)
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

    static func foldedGuideID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func baseGuideID(_ id: String) -> String {
        let folded = foldedGuideID(id)
        guard let at = folded.firstIndex(of: "@") else { return folded }
        return String(folded[..<at])
    }

    static func isArtFeedID(_ id: String) -> Bool {
        guard let at = id.lastIndex(of: "@") else { return false }
        return id[id.index(after: at)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "art"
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

    private static let resolutionQualifiers: Set<String> = [
        "SD", "HD", "FHD", "UHD", "4K", "2160P", "1080P", "720P", "576P", "480P", "360P", "240P"
    ]

    private func feedQualifiersAreCompatible(
        playlistID: String?,
        playlistName: String,
        guideID: String,
        guideName: String,
        broadcastCallSign: String? = nil
    ) -> Bool {
        func qualifier(_ id: String) -> String? {
            guard let separator = id.lastIndex(of: "@") else { return nil }
            let value = String(id[id.index(after: separator)...]).uppercased()
            if Self.resolutionQualifiers.contains(value) { return nil }
            if let broadcastCallSign, value.replacingOccurrences(of: "-", with: "") == broadcastCallSign { return nil }
            return value
        }
        if let playlistID, qualifier(playlistID) != qualifier(guideID) { return false }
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
