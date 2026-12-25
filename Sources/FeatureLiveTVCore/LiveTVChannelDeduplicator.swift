import CoreModels
import Foundation

/// Options controlling multi-provider and within-provider Live TV channel deduplication.
public struct LiveTVDeduplicationOptions: Equatable, Sendable {
    /// On by default: collapses matching channels across providers and within-provider
    /// quality/backup variants into one logical guide row.
    public var isEnabled: Bool
    /// Ordered configured source IDs; earlier IDs break ties when quality is equal.
    public var providerPriority: [String]
    /// Whether within-provider quality/backup variants also collapse (true by default).
    public var collapseWithinProvider: Bool

    public init(
        isEnabled: Bool = true,
        providerPriority: [String] = [],
        collapseWithinProvider: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.providerPriority = LiveTVViewSettings.sanitizedProviderPriority(providerPriority)
        self.collapseWithinProvider = collapseWithinProvider
    }
}

public enum LiveTVDeduplicationMatchReason: String, Codable, Equatable, Sendable {
    case unique
    case sharedStationID
    case canonicalNameAndPlace
    case showLoopTitle
}

/// One logical guide row backed by one or more provider channels in ranked failover order.
public struct LiveTVLogicalChannel: Identifiable, Equatable, Sendable {
    public let id: String
    public let primary: LiveTVPrototypeChannel
    /// All backing channels in ranked playback order (`backingChannels.first == primary`).
    public let backingChannels: [LiveTVPrototypeChannel]
    public let matchReason: LiveTVDeduplicationMatchReason
    /// Single chosen EPG donor channel ID (may differ from `primary.id` when a peer has listings).
    public let guideDonorChannelID: String?
    /// Programmes from the single chosen guide donor (never interleaved across feeds).
    public let programs: [LiveTVPrototypeProgram]
    /// Union of categories across all backing channels so Smart Guides see every tag.
    public let mergedCategories: [String]
    /// Best available logo URL across backing channels.
    public let mergedLogoURL: URL?
    /// Backing source IDs in ranked order (deduplicated).
    public let sourceIDs: [String]

    public var alternates: [LiveTVPrototypeChannel] { Array(backingChannels.dropFirst()) }
    public var isMultiProvider: Bool {
        Set(backingChannels.map { $0.configuredSourceID ?? $0.source.rawValue }).count > 1
    }
    public var isCollapsed: Bool { backingChannels.count > 1 }
    public var allChannelIDs: Set<String> { Set(backingChannels.map(\.id)) }

    /// The channel presented in the guide row: keeps `primary.id` and playback attributes while
    /// carrying the unioned categories and best available artwork from its backing sources.
    /// It takes the lowest number among them, so combining never moves a channel further down the guide.
    public var presentedChannel: LiveTVPrototypeChannel {
        guard isCollapsed else { return primary }
        let bestGuideLogo = primary.guideLogoURL ?? backingChannels.compactMap(\.guideLogoURL).first
        // The number and its provider label come from the same source; the primary's own wins a tie.
        let numbered = backingChannels.min { $0.number < $1.number } ?? primary
        let bestLogo = primary.logoURL ?? backingChannels.compactMap(\.logoURL).first
        let bestCountry = primary.country ?? backingChannels.compactMap(\.country).first
        let bestLanguage = primary.language ?? backingChannels.compactMap(\.language).first
        let bestGuideID = primary.guideID ?? backingChannels.compactMap(\.guideID).first
        let bestGuideName = primary.guideName ?? backingChannels.compactMap(\.guideName).first
        return LiveTVPrototypeChannel(
            id: primary.id,
            number: numbered.number,
            name: primary.name,
            category: mergedCategories.first ?? primary.category,
            symbol: primary.symbol,
            accent: primary.accent,
            source: primary.source,
            tagline: primary.tagline,
            logoURL: bestLogo,
            streamURL: primary.streamURL,
            logoNeedsDarkBackground: primary.logoNeedsDarkBackground,
            guideID: bestGuideID,
            guideName: bestGuideName,
            httpHeaders: primary.httpHeaders,
            playlistSourceID: primary.playlistSourceID,
            language: bestLanguage,
            country: bestCountry,
            groups: mergedCategories.isEmpty ? primary.groups : mergedCategories,
            plozzChannelMood: primary.plozzChannelMood,
            tags: primary.tags,
            eventSlot: primary.eventSlot,
            guideLogoURL: bestGuideLogo,
            loopTitle: primary.loopTitle,
            replayAvailability: primary.replayAvailability,
            providerNumber: numbered.providerNumber
        )
    }
}

public struct LiveTVChannelDeduplicationNearMiss: Codable, Equatable, Sendable {
    public let baseName: String
    public let leftSource: String
    public let leftName: String
    public let rightSource: String
    public let rightName: String
    public let reason: String

    public init(
        baseName: String, leftSource: String, leftName: String,
        rightSource: String, rightName: String, reason: String
    ) {
        self.baseName = baseName
        self.leftSource = leftSource
        self.leftName = leftName
        self.rightSource = rightSource
        self.rightName = rightName
        self.reason = reason
    }
}

public struct LiveTVChannelDeduplicationResult: Sendable {
    public let logicalChannels: [LiveTVLogicalChannel]
    public let nearMisses: [LiveTVChannelDeduplicationNearMiss]
    public let rawCount: Int
    public let epgUpliftedCount: Int
}

/// Aggregates and deduplicates Live TV channels across multiple providers (M3U, Xtream,
/// Jellyfin, Plex, Emby) and within-provider quality/backup variants into provider-agnostic
/// logical channels while strictly preserving country, language, regional affiliate, call-sign,
/// time-shift, event-slot, radio, and library-channel boundaries.
public enum LiveTVChannelDeduplicator {
    public static func deduplicate(
        channels: [LiveTVPrototypeChannel],
        options: LiveTVDeduplicationOptions = LiveTVDeduplicationOptions(),
        programsByChannelID: [String: [LiveTVPrototypeProgram]] = [:],
        resolvedStationByChannelID: [String: String] = [:],
        measuredQuality: LiveChannelMeasuredQualityStore? = nil,
        unhealthyChannelIDs: Set<String> = [],
        now: Date = Date(),
        collectNearMisses: Bool = false
    ) -> LiveTVChannelDeduplicationResult {
        guard options.isEnabled, !channels.isEmpty else {
            let unmerged = channels.map { channel -> LiveTVLogicalChannel in
                let sourceID = channel.configuredSourceID ?? channel.source.rawValue
                let programs = programsByChannelID[channel.id] ?? []
                return LiveTVLogicalChannel(
                    id: channel.id,
                    primary: channel,
                    backingChannels: [channel],
                    matchReason: .unique,
                    guideDonorChannelID: programs.isEmpty ? nil : channel.id,
                    programs: programs,
                    mergedCategories: channel.categories,
                    mergedLogoURL: channel.guideLogoURL ?? channel.logoURL,
                    sourceIDs: [sourceID]
                )
            }
            return LiveTVChannelDeduplicationResult(
                logicalChannels: unmerged,
                nearMisses: [],
                rawCount: channels.count,
                epgUpliftedCount: 0
            )
        }

        var classifier = LiveTVLineupClassifier()
        var labels = LiveTVChannelLabelParser(channels: channels)
        var descriptors = channels.map { channel in
            ChannelDescriptor(
                channel: channel,
                reading: labels.read(channel),
                resolvedStationID: resolvedStationByChannelID[channel.id],
                classifier: &classifier
            )
        }
        stripPoisonedProviderStationIDs(&descriptors)
        resolveKeys(&descriptors)
        shareCallSigns(&descriptors)
        markShowGroups(&descriptors)

        // Union-find over candidate merge keys, followed by strict split-guard refinement.
        var parent = Array(descriptors.indices)
        func find(_ x: Int) -> Int {
            var root = x
            while parent[root] != root { root = parent[root] }
            var cur = x
            while parent[cur] != root {
                let next = parent[cur]
                parent[cur] = root
                cur = next
            }
            return root
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            guard ra != rb else { return }
            if ra < rb { parent[rb] = ra } else { parent[ra] = rb }
        }

        var anchorsByStationKey: [String: [Int]] = [:]
        var anchorByCanonicalKey: [String: Int] = [:]
        var anchorByLoopKey: [String: Int] = [:]
        var anchorByCallSignKey: [String: Int] = [:]
        var anchorByUnplacedKey: [String: Int] = [:]
        // The countries each name is filed under, so a row that states none can join the only one it could mean.
        var countriesByName: [String: Set<String>] = [:]
        for item in descriptors where item.isMergeable {
            if let name = item.placelessName, let country = item.country { countriesByName[name, default: []].insert(country) }
        }

        for index in descriptors.indices {
            let item = descriptors[index]
            guard item.isMergeable else { continue }
            if let stationKey = item.stationMergeKey {
                var anchors = anchorsByStationKey[stationKey] ?? []
                if let compatible = anchors.first(where: { namesCompatible(descriptors[$0], item) }) {
                    union(compatible, index)
                } else {
                    anchors.append(index)
                    anchorsByStationKey[stationKey] = anchors
                }
            }
            if let canonicalKey = item.canonicalMergeKey {
                if let anchor = anchorByCanonicalKey[canonicalKey] { union(anchor, index) }
                else { anchorByCanonicalKey[canonicalKey] = index }
            }
            if let name = item.placelessName {
                let countries = countriesByName[name] ?? []
                // One-word names ("Dave", "Vox") are reused across countries, so they join only other rows without a country.
                let identifiesCountry = countries.count == 1 && item.semanticTokens.count >= 2
                if item.country == nil || identifiesCountry {
                    let key = identifiesCountry ? name : "?|" + name
                    if let anchor = anchorByUnplacedKey[key] { union(anchor, index) }
                    else { anchorByUnplacedKey[key] = index }
                }
                if item.countryIsFromStationID, !identifiesCountry, item.semanticTokens.count >= 2 {
                    if let anchor = anchorByUnplacedKey["?|" + name] { union(anchor, index) }
                    else { anchorByUnplacedKey["?|" + name] = index }
                }
            }
            for callKey in [item.callSignMergeKey, item.marketMergeKey, item.wordSetMergeKey].compactMap({ $0 }) {
                if let anchor = anchorByCallSignKey[callKey] { union(anchor, index) }
                else { anchorByCallSignKey[callKey] = index }
            }
            if let loopKey = item.loopMergeKey {
                if let anchor = anchorByLoopKey[loopKey] { union(anchor, index) }
                else { anchorByLoopKey[loopKey] = index }
            }
        }

        var rawGroups: [Int: [Int]] = [:]
        for index in descriptors.indices {
            rawGroups[find(index), default: []].append(index)
        }

        var refinedGroups: [[Int]] = []
        for root in rawGroups.keys.sorted() {
            let members = rawGroups[root] ?? []
            guard members.count > 1 else {
                refinedGroups.append(members)
                continue
            }
            var subgroups: [[Int]] = []
            // Rows with the very same name gather first, so a looser match cannot claim one and shut the others out.
            // The most common spelling goes first.
            var names: [String: (first: Int, count: Int)] = [:]
            for index in members {
                if let name = descriptors[index].canonicalMergeKey { names[name, default: (index, 0)].count += 1 }
            }
            func order(_ index: Int) -> (Int, Int, Int, Int) {
                let item = descriptors[index]
                let name = item.canonicalMergeKey.flatMap { names[$0] } ?? (index, 1)
                return (item.kind != .showLoop ? 1 : item.isLoopByGroupOnly ? 2 : 0, -name.count, name.first, index)
            }
            for index in members.sorted(by: { order($0) < order($1) }) {
                let candidate = descriptors[index]
                let compatibleSlots = subgroups.indices.filter { slot in
                    subgroups[slot].allSatisfy { existing in
                        !contradicts(
                            descriptors[existing],
                            candidate,
                            collapseWithinProvider: options.collapseWithinProvider
                        )
                    }
                }
                let exactLanguageAndStation = compatibleSlots.first { slot in
                    guard let key = candidate.stationMergeKey, let lang = candidate.language else { return false }
                    return subgroups[slot].contains {
                        descriptors[$0].stationMergeKey == key && descriptors[$0].language == lang
                    }
                }
                let exactLanguage = compatibleSlots.first { slot in
                    guard let lang = candidate.language else { return false }
                    return subgroups[slot].contains { descriptors[$0].language == lang }
                }
                let stationPreferred = compatibleSlots.first { slot in
                    guard let key = candidate.stationMergeKey else { return false }
                    return subgroups[slot].contains { descriptors[$0].stationMergeKey == key }
                }
                // A row filed under 24/7 without saying so itself is the channel of that name when there is one (`US| EPIX`).
                let namedChannel = !candidate.isLoopByGroupOnly ? nil : compatibleSlots.first { slot in
                    subgroups[slot].contains {
                        descriptors[$0].kind != .showLoop && descriptors[$0].canonicalMergeKey == candidate.canonicalMergeKey
                    }
                }
                if let slot = namedChannel ?? exactLanguageAndStation ?? exactLanguage ?? stationPreferred ?? compatibleSlots.first {
                    subgroups[slot].append(index)
                } else {
                    subgroups.append([index])
                }
            }
            refinedGroups.append(contentsOf: subgroups.map { $0.sorted() })
        }
        refinedGroups.sort { ($0.first ?? 0) < ($1.first ?? 0) }

        let priorityRank = Dictionary(
            uniqueKeysWithValues: options.providerPriority.enumerated().map { ($0.element, $0.offset) }
        )

        var logicalChannels: [LiveTVLogicalChannel] = []
        logicalChannels.reserveCapacity(refinedGroups.count)
        var epgUpliftedCount = 0
        var usedIDs = Set<String>()

        for group in refinedGroups {
            let items = group.map { descriptors[$0] }
            let ranked = items.sorted { lhs, rhs in
                channelPrecedes(
                    lhs, rhs,
                    priorityRank: priorityRank,
                    programsByChannelID: programsByChannelID,
                    measuredQuality: measuredQuality,
                    unhealthyChannelIDs: unhealthyChannelIDs,
                    now: now
                )
            }
            let backing = ranked.map(\.channel)
            let primary = backing[0]
            let guidePick = pickGuideDonor(
                from: ranked,
                programsByChannelID: programsByChannelID,
                priorityRank: priorityRank,
                now: now
            )
            if let donor = guidePick.donorID, donor != primary.id,
               (programsByChannelID[primary.id] ?? []).isEmpty {
                epgUpliftedCount += 1
            }

            let reason: LiveTVDeduplicationMatchReason
            if backing.count == 1 {
                reason = .unique
            } else if Set(items.compactMap(\.loopMergeKey)).count == 1, items.allSatisfy({ $0.loopMergeKey != nil }) {
                reason = .showLoopTitle
            } else if Set(items.compactMap(\.stationMergeKey)).count == 1, items.allSatisfy({ $0.stationMergeKey != nil }) {
                reason = .sharedStationID
            } else {
                reason = .canonicalNameAndPlace
            }

            var seenCategories = Set<String>()
            var mergedCategories: [String] = []
            for channel in backing {
                for category in channel.categories where seenCategories.insert(category).inserted {
                    mergedCategories.append(category)
                }
            }

            var seenSources = Set<String>()
            var sourceIDs: [String] = []
            for channel in backing {
                let sourceID = channel.configuredSourceID ?? channel.source.rawValue
                if seenSources.insert(sourceID).inserted { sourceIDs.append(sourceID) }
            }

            let mergedLogoURL = backing.compactMap { $0.guideLogoURL ?? $0.logoURL }.first
            // Rows kept apart despite sharing a key (`EDEN` the channel, `24/7 EDEN` the show) still need their own identity.
            var logicalID = canonicalLogicalID(for: items, primary: primary)
            if !usedIDs.insert(logicalID).inserted {
                logicalID += "|" + (backing.map(\.id).min() ?? primary.id)
                usedIDs.insert(logicalID)
            }

            logicalChannels.append(LiveTVLogicalChannel(
                id: logicalID,
                primary: primary,
                backingChannels: backing,
                matchReason: reason,
                guideDonorChannelID: guidePick.donorID,
                programs: guidePick.programs,
                mergedCategories: mergedCategories,
                mergedLogoURL: mergedLogoURL,
                sourceIDs: sourceIDs
            ))
        }

        let nearMisses = collectNearMisses ? computeNearMisses(descriptors: descriptors, groups: refinedGroups) : []
        return LiveTVChannelDeduplicationResult(
            logicalChannels: logicalChannels,
            nearMisses: nearMisses,
            rawCount: channels.count,
            epgUpliftedCount: epgUpliftedCount
        )
    }

    // MARK: - Channel Descriptor & Matching Keys

    private struct ChannelDescriptor {
        let channel: LiveTVPrototypeChannel
        let sourceKey: String
        let kind: LiveTVChannelKind
        let isAdult: Bool
        var country: String?
        /// Only the guide ID states the country; the list itself does not.
        let countryIsFromStationID: Bool
        var language: String?
        let cleanedName: String
        let normalizedBaseName: String
        let semanticTokens: [String]
        let numericTokens: [String]
        let slashVariants: [[String]]
        let words: [String]
        let callSign: String?
        var places: [String]
        var feedQualifiers: Set<String>
        let plusShift: String?
        var stationStem: String?
        var stationMergeKey: String?
        var canonicalMergeKey: String?
        /// A licensed station's call sign and network: the same affiliate however its city and state are written.
        var callSignMergeKey: String?
        /// The name with its feed, place and shift but no country; `nil` when the name is too generic to identify a channel.
        var placelessName: String?
        /// The words of a long name in any order: `NEWS 12 NEW JERSEY`, `NEW JERSEY 12 NEWS`.
        var wordSetMergeKey: String? {
            guard kind != .showLoop, let country, semanticTokens.count >= 4 else { return nil }
            return "words|\(country)|\(feedToken)|\(semanticTokens.sorted().joined(separator: " "))"
        }
        var loopMergeKey: String?
        /// The compact name, its optional filler words (`TV`, `Channel`, `Network`) and the feed facts, until `resolveKeys` joins them.
        var compactName = ""
        var fillerWords = ""
        var feedToken = ""
        /// Network, dial number and city of a US affiliate written without a shared call sign (`ABC 2 [BATON ROUGE]`).
        var market: (network: String, number: String?, city: String)?
        var marketMergeKey: String?
        var loopTitle: (key: String, year: String?, version: String?)?
        /// A loop only because of its group; its own name does not say `24/7` (`US| EPIX` in `24/7 MOVIES`).
        var isLoopByGroupOnly = false
        /// A regular channel with its own guide ID has this name too (`24/7 LIFETIME`), so the title may mean that brand.
        var sharesChannelName = false
        /// A one-show FAST channel carries this title.
        var isFastTitle = false
        /// Its group holds one-show channels, so the name is the show's.
        var isInShowGroup = false
        let parsedTags: [IPTVChannelTag]
        let isBackup: Bool
        let isMergeable: Bool

        init(
            channel: LiveTVPrototypeChannel,
            reading: LiveTVChannelLabelParser.Reading,
            resolvedStationID: String?,
            classifier: inout LiveTVLineupClassifier
        ) {
            self.channel = channel
            self.sourceKey = channel.configuredSourceID ?? channel.source.rawValue
            let groups = channel.categories

            let placement = classifier.placement(of: channel)
            let placementRule = classifier.lastRule
            self.isAdult = (placement == .adult)

            let rawKind = LiveTVChannelKind.classify(name: channel.name, groups: groups)
            let hasEventSlot = channel.eventSlot != nil || rawKind == .event
            if channel.symbol == "radio" || rawKind == .radio {
                self.kind = .radio
            } else if channel.isSectionMarker || rawKind == .sectionMarker {
                self.kind = .sectionMarker
            } else if hasEventSlot {
                self.kind = .event
            } else if channel.loopTitle != nil || rawKind == .showLoop {
                self.kind = .showLoop
            } else {
                self.kind = rawKind
            }

            let split = IPTVChannelName.split(channel.name, groups: groups)
            var tags = channel.tags
            for tag in split.tags where !tags.contains(tag) { tags.append(tag) }
            self.parsedTags = tags
            self.isBackup = tags.contains(.backup)
                || channel.name.range(of: #"(?i)(?:^|[\s(\[])(?:bk|backup)(?:$|[\s)\]])"#, options: .regularExpression) != nil

            let facts = LiveTVGuideStationIndex.RowFacts(name: reading.name, groups: groups)
            self.cleanedName = facts.cleaned
            self.words = facts.words

            let effectiveStationID = resolvedStationID ?? channel.guideID
            let stationCountry = effectiveStationID.flatMap(LiveTVChannelDeduplicator.stationCountryCode(in:))

            let listedCountry: String? = {
                // A provider's own country or group outranks anything read from the name.
                if case .country(let code) = placement, !placementRule.hasPrefix("name-prefix") { return code }
                if let country = reading.country { return country }
                if case .country(let code) = placement { return code }
                if let tagCountry = tags.compactMap(\.country).first { return tagCountry == "UK" ? "GB" : tagCountry }
                return nil
            }()
            let resolvedCountry = listedCountry ?? stationCountry
            self.countryIsFromStationID = listedCountry == nil && stationCountry != nil
            self.country = resolvedCountry

            let resolvedLanguage: String? = {
                if let lang = reading.language ?? facts.language { return lang.uppercased() }
                if let lang = tags.compactMap(\.language).first { return lang.uppercased() }
                // `English`, `eng` and `EN` are one language; a field naming several says nothing about this feed.
                if let lang = LiveTVRegionMetadata.singleLanguageCode(channel.languages) { return lang.uppercased() }
                for group in groups {
                    if let groupLang = IPTVChannelName.split(group).tags.compactMap(\.language).first {
                        return groupLang.uppercased()
                    }
                    let upper = group.uppercased()
                    if upper.contains(" FR") || upper.hasSuffix("|FR") || upper.contains("FRENCH") || upper.contains("QUEBEC") {
                        return "FR"
                    }
                }
                return nil
            }()
            self.language = resolvedLanguage

            let marketAffiliate = LiveTVMarketAffiliate(channel.name)
            // Only the US and Canada license K/W/C call signs; elsewhere `WELT` is just a word.
            let licensesCallSigns = resolvedCountry == nil || resolvedCountry == "US" || resolvedCountry == "CA"
            // One written in brackets is meant as a call sign, which `WACO` in `CBS 10 WACO TX (KWTX)` is not.
            let bracketed = channel.name.range(of: #"(?<=[(\[])[KW][A-Z]{3}(?=[)\]])"#, options: .regularExpression).map { String(channel.name[$0]) }
            self.callSign = !licensesCallSigns ? nil : marketAffiliate?.sign.uppercased()
                ?? bracketed
                ?? facts.callSign?.full.uppercased()
                ?? LiveTVChannelDeduplicator.explicitCallSign(in: channel.name)
            self.places = LiveTVChannelRegion.places(name: IPTVChannelName.split(reading.name).name
                .replacingOccurrences(of: "westcountry", with: "West Country", options: .caseInsensitive), groups: groups, country: resolvedCountry)
            self.feedQualifiers = LiveTVChannelDeduplicator.feedQualifiers(
                in: reading.name, stationID: effectiveStationID, isAffiliate: self.callSign != nil)
            self.plusShift = LiveTVChannelDeduplicator.plusShift(in: channel.name, stationID: effectiveStationID)

            let normalized = LiveTVChannelDeduplicator.normalizeBaseName(
                self.plusShift == nil ? facts.cleaned : LiveTVChannelDeduplicator.removingShift(facts.cleaned), country: resolvedCountry)
                .nonEmpty ?? LiveTVChannelDeduplicator.normalizeBaseName(reading.name, country: resolvedCountry)
            self.normalizedBaseName = normalized
            let tokenInfo = LiveTVChannelDeduplicator.semanticTokenInfo(
                cleaned: facts.cleaned,
                normalizedBaseName: normalized,
                country: resolvedCountry
            )
            self.semanticTokens = tokenInfo.tokens
            self.numericTokens = tokenInfo.numbers
            self.slashVariants = tokenInfo.slashVariants

            let stem = effectiveStationID.flatMap(LiveTVChannelDeduplicator.canonicalStationStem(of:))
            self.stationStem = stem

            let canMerge = channel.source != .plozz
                && self.kind != .sectionMarker
                && self.kind != .event
                && self.kind != .radio
                && (self.kind == .showLoop || !LiveTVChannelDeduplicator.isScheduledSlot(channel.name))
            self.isMergeable = canMerge

            guard canMerge else {
                self.stationMergeKey = nil
                self.canonicalMergeKey = nil
                self.loopMergeKey = nil
                return
            }

            self.canonicalMergeKey = nil
            self.loopMergeKey = nil
            let identity: (name: String, filler: String)
            if self.kind == .showLoop {
                self.stationMergeKey = nil
                self.stationStem = nil
                // From the name without its labels, so `EN| JUMANJI` and `UK: 24/7 JUMANJI` read the same.
                guard let title = LiveTVChannelKind.showLoopTitle(name: reading.name, groups: groups, includingActors: true)
                    ?? channel.loopTitle else { return }
                let parts = LiveTVChannelDeduplicator.loopTitleParts(title)
                guard !parts.key.isEmpty else { return }
                self.loopTitle = parts
                self.isLoopByGroupOnly = !channel.name.contains("24/7")
                identity = (parts.key, "")
                self.feedToken = "|||"
            } else {
                identity = LiveTVChannelDeduplicator.compactIdentity(of: normalized)
                let feed = self.feedQualifiers.sorted().joined(separator: ",")
                let shift = self.plusShift ?? ""
                self.feedToken = "\(self.places.map { $0.lowercased() }.joined(separator: "-"))|\(self.places.isEmpty ? self.callSign ?? "" : "")|\(shift)|\(feed)"
                if let stem, !stem.isEmpty {
                    self.stationMergeKey = "station|\(resolvedCountry ?? stationCountry ?? "")|\(stem)|\(shift)|\(feed)"
                } else {
                    self.stationMergeKey = nil
                }
            }
            self.compactName = identity.name
            self.fillerWords = identity.filler
            guard self.kind != .showLoop else { return }

            if resolvedCountry == "US", self.plusShift == nil {
                self.market = LiveTVChannelDeduplicator.market(normalized: normalized, callSign: self.callSign)
            }

            if let country = resolvedCountry, let callSign = self.callSign, let network = tokenInfo.tokens.first(where: { LiveTVCallSignData.networks[$0] != nil }) ?? tokenInfo.tokens.first,
               LiveTVChannelDeduplicator.isCorroborated(callSign: callSign, network: network, in: channel.name) {
                self.callSignMergeKey = "call|\(country)|\(callSign.prefix(4))|\(network)"
            }
        }

        /// Reads the row as the unlabelled national feed.
        mutating func dropEastLabel(name: String) {
            compactName = name
            feedQualifiers.remove("east")
            places.removeAll { $0.lowercased() == "east" }
            var parts = feedToken.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            parts[0] = places.map { $0.lowercased() }.joined(separator: "-")
            parts[parts.count - 1] = feedQualifiers.sorted().joined(separator: ",")
            feedToken = parts.joined(separator: "|")
            if let stationStem {
                stationMergeKey = "station|\(country ?? "")|\(stationStem)|\(plusShift ?? "")|\(parts[parts.count - 1])"
            }
        }

        /// The number beside the network (`ABC 7`), not every digit in the row (`WLS ABC 7 A3`).
        var dialNumber: String? {
            guard let network = semanticTokens.firstIndex(where: { LiveTVCallSignData.networks[$0] != nil }) else { return numericTokens.first }
            let next = network + 1
            return next < semanticTokens.count && semanticTokens[next].allSatisfy(\.isNumber) ? semanticTokens[next] : nil
        }

        /// The name is only category words and numbers (`Sports 1`), so it identifies nothing without a country.
        var isGenericName: Bool {
            semanticTokens.allSatisfy { token in
                token.allSatisfy(\.isNumber) || LiveTVChannelDeduplicator.genericOnlyNames.contains(token)
                    || LiveTVChannelDeduplicator.genericOnlyNames.contains(token + "s")
            }
        }
    }

    /// A list that never states a country is usually one country's list. When a good share of its names belong to channels other
    /// lists file under a single country, its rows are read as that country's.
    private static func inferSourceCountries(_ descriptors: inout [ChannelDescriptor]) {
        var countriesByName: [String: Set<String>] = [:]
        var rows: [String: (total: Int, placed: Int)] = [:]
        for item in descriptors where item.isMergeable && !item.compactName.isEmpty {
            rows[item.sourceKey, default: (0, 0)].total += 1
            guard let country = item.country else { continue }
            rows[item.sourceKey, default: (0, 0)].placed += 1
            countriesByName[item.compactName, default: []].insert(country)
        }
        let unplaced = Set(rows.filter { $0.value.placed * 20 < $0.value.total }.keys)
        guard !unplaced.isEmpty, !countriesByName.isEmpty else { return }
        var votes: [String: [String: Int]] = [:]
        for item in descriptors where unplaced.contains(item.sourceKey) && item.country == nil && !item.isGenericName {
            guard let countries = countriesByName[item.compactName], countries.count == 1, let country = countries.first else { continue }
            votes[item.sourceKey, default: [:]][country, default: 0] += 1
        }
        let inferred = votes.compactMapValues { counts -> String? in
            let total = counts.values.reduce(0, +)
            guard let best = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), total >= 20, best.value * 10 >= total * 9 else { return nil }
            return best.key
        }
        for index in descriptors.indices where descriptors[index].country == nil {
            let item = descriptors[index]
            guard let country = inferred[item.sourceKey], let total = rows[item.sourceKey]?.total,
                  (votes[item.sourceKey]?[country] ?? 0) * 5 >= total else { continue }
            descriptors[index].country = country
        }
    }

    /// Builds the name keys, using the whole lineup to settle what one row cannot: whether `TV` or `Channel` is optional in a
    /// name, which language an unlabelled row is in, and which station a network and city mean without a number.
    private static func resolveKeys(_ descriptors: inout [ChannelDescriptor]) {
        inferSourceCountries(&descriptors)
        settleSpellings(&descriptors)
        settleEastFeeds(&descriptors)
        struct Evidence {
            var fillers = Set<String>()
            var languages = Set<String>()
            var sourcesStatingLanguage = Set<String>()
            var sourcesOmittingLanguage = Set<String>()
        }
        var evidence: [String: Evidence] = [:]
        var numbersByMarket: [String: Set<String>] = [:]
        var yearsByLoop: [String: Set<String>] = [:]
        func scope(_ item: ChannelDescriptor) -> String { "\(item.country ?? "?")|\(item.compactName)|\(item.feedToken)" }

        for item in descriptors where item.isMergeable && !item.compactName.isEmpty {
            let key = scope(item)
            if !item.fillerWords.isEmpty { evidence[key, default: .init()].fillers.insert(item.fillerWords) }
            if let language = item.language {
                evidence[key, default: .init()].languages.insert(language)
                evidence[key, default: .init()].sourcesStatingLanguage.insert(item.sourceKey)
            } else {
                evidence[key, default: .init()].sourcesOmittingLanguage.insert(item.sourceKey)
            }
            if let market = item.market, let number = market.number {
                numbersByMarket["\(market.network)|\(market.city)", default: []].insert(number)
            }
            if let loop = item.loopTitle, let year = loop.year { yearsByLoop[loop.key, default: []].insert(year) }
        }

        var languagesBySource: [String: Set<String>] = [:]
        for item in descriptors where item.isMergeable {
            if let country = item.country, let language = item.language { languagesBySource["\(item.sourceKey)|\(country)", default: []].insert(language) }
        }

        let fastTitles = Set(descriptors.lazy.filter { $0.kind == .fast }.map(\.compactName))
        let channelNames = Set(descriptors.lazy.filter { $0.kind == .linear && $0.stationStem != nil }.map(\.compactName))

        for index in descriptors.indices where descriptors[index].isMergeable && !descriptors[index].compactName.isEmpty {
            let item = descriptors[index]
            descriptors[index].isFastTitle = fastTitles.contains(item.compactName)
            descriptors[index].sharesChannelName = item.kind == .showLoop && channelNames.contains(item.compactName)
            let known = evidence[scope(item)] ?? Evidence()
            // One list writes `CA FR: RDS`, another `CA: RDS`. A list that writes both means two channels, unless it labels every
            // language of that country (`CA EN:`, `CA FR:`, `CA:`) and a second list knows the name in that one language only.
            let writesBoth = known.sourcesStatingLanguage.intersection(known.sourcesOmittingLanguage)
            if item.language == nil, let country = item.country, known.languages.count == 1,
               writesBoth.isEmpty || (known.sourcesStatingLanguage.count > 1
                   && writesBoth.allSatisfy { (languagesBySource["\($0)|\(country)"]?.count ?? 0) > 1 }) {
                descriptors[index].language = known.languages.first
            }
            // `NFL Network` and `NFL Channel` are different, so the word is optional only when the variants do not compete:
            // `GREAT TV` and `GREAT TV CHANNEL` do not.
            let filler = !isNested(known.fillers) || item.isGenericName ? item.fillerWords : ""
            let name = "\(item.compactName)|\(filler)|\(item.feedToken)"
            if !item.isGenericName { descriptors[index].placelessName = item.kind == .showLoop ? nil : name }
            if let country = item.country, !genericOnlyNames.contains(item.normalizedBaseName) {
                descriptors[index].canonicalMergeKey = "name|\(country)|\(name)"
            }
            if let market = item.market {
                let place = "\(market.network)|\(market.city)"
                let numbers = numbersByMarket[place] ?? []
                if let number = market.number ?? (numbers.count == 1 ? numbers.first : nil) {
                    descriptors[index].marketMergeKey = "market|\(place)|\(number)"
                }
            }
            if let loop = item.loopTitle {
                // A loop is defined by its show and language; which country's section lists it does not change it,
                // except for formats that each country produces for itself.
                let language = descriptors[index].language ?? item.country.flatMap(defaultLanguage(forCountry:)) ?? "?"
                let version = nationalFormats.contains(loop.key) ? loop.version ?? item.country ?? "?" : ""
                let year = (yearsByLoop[loop.key]?.count ?? 0) > 1 ? loop.year ?? "" : ""
                descriptors[index].loopMergeKey = "loop|\(language)|\(version)|\(loop.key)|\(year)"
            }
        }
    }

    /// Reads a long name that differs from another by one letter as the same name (`REAL AMERICAN VOICE`, `REAL AMERICA'S VOICE`),
    /// unless one list carries both, which makes them two channels. The more common spelling wins.
    private static func settleSpellings(_ descriptors: inout [ChannelDescriptor]) {
        let minimumLength = 12
        struct Spelling { var rows = 0; var sources = Set<String>() }
        struct Name: Hashable { let scope: String; let text: String }
        func name(_ item: ChannelDescriptor) -> Name? {
            guard item.isMergeable, item.market == nil, item.callSign == nil,
                  item.compactName.count >= minimumLength,
                  item.compactName.range(of: #"^[\p{Latin}\p{N}]+$"#, options: .regularExpression) != nil else { return nil }
            let scope = item.kind == .showLoop ? "loop" : "\(item.country ?? "?")|\(item.feedToken)"
            return Name(scope: scope, text: item.compactName)
        }
        var spellings: [Name: Spelling] = [:]
        for item in descriptors {
            guard let name = name(item) else { continue }
            spellings[name, default: Spelling()].rows += 1
            spellings[name, default: Spelling()].sources.insert(item.sourceKey)
        }
        // Two texts one edit apart share a form with one letter removed. Digits stay, as they number channels.
        var namesByForm: [Name: [Name]] = [:]
        for name in spellings.keys {
            let letters = Array(name.text)
            var forms: Set<String> = [name.text]
            for index in letters.indices where letters[index].isLetter {
                forms.insert(String(letters[..<index] + letters[(index + 1)...]))
            }
            for form in forms { namesByForm[Name(scope: name.scope, text: form), default: []].append(name) }
        }
        func precedes(_ lhs: Name, _ rhs: Name) -> Bool {
            let left = spellings[lhs]?.rows ?? 0, right = spellings[rhs]?.rows ?? 0
            return left == right ? lhs.text < rhs.text : left > right
        }
        var settled: [Name: Name] = [:]
        for names in namesByForm.values where names.count > 1 {
            for name in names {
                for other in names where other != name && precedes(other, name) {
                    guard let own = spellings[name], let theirs = spellings[other], own.sources.isDisjoint(with: theirs.sources),
                          // A final letter names a feed (`XTRA N`), so only a slip inside the name counts.
                          name.text.last == other.text.last,
                          levenshteinDistance(name.text, other.text, limit: 1) == 1 else { continue }
                    if let current = settled[name], precedes(current, other) { continue }
                    settled[name] = other
                }
            }
        }
        guard !settled.isEmpty else { return }
        for index in descriptors.indices {
            // One step only: a chain of slips can lead to another channel.
            guard let own = name(descriptors[index]), let common = settled[own], settled[common] == nil else { continue }
            descriptors[index].compactName = common.text
            if descriptors[index].loopTitle != nil { descriptors[index].loopTitle?.key = common.text }
        }
    }

    /// Whether each filler variant contains the shorter ones (`TV`, `TV Channel`).
    private static func isNested(_ fillers: Set<String>) -> Bool {
        guard fillers.count > 1 else { return true }
        let variants = fillers.map { Set($0.split(separator: "+")) }.sorted { $0.count < $1.count }
        return zip(variants, variants.dropFirst()).allSatisfy { $0.isSubset(of: $1) }
    }

    /// A list that carries `DISNEY JR` and `DISNEY JR WEST` means the East feed by the first, so another list's
    /// `DISNEY JR EAST` is that channel. Not when any list carries both an unlabelled and an East row.
    private static func settleEastFeeds(_ descriptors: inout [ChannelDescriptor]) {
        struct Feeds { var plain = false; var east = false; var west = false }
        func scope(_ item: ChannelDescriptor) -> String? {
            guard item.isMergeable, item.kind != .showLoop, !item.compactName.isEmpty, let country = item.country,
                  country == "US" || country == "CA", item.callSign == nil,
                  LiveTVCallSignData.networks[item.compactName] == nil else { return nil }
            // One coast at most; other feed words stay part of the name's identity.
            let others = item.feedQualifiers.subtracting(["east", "west"]).sorted().joined(separator: ",")
            let places = item.places.filter { !["east", "west"].contains($0.lowercased()) }.joined(separator: "-")
            return "\(country)|\(coastlessName(item))|\(places)|\(item.plusShift ?? "")|\(others)"
        }
        var feedsByScope: [String: [String: Feeds]] = [:]
        for item in descriptors {
            guard let key = scope(item) else { continue }
            var feeds = feedsByScope[key]?[item.sourceKey] ?? Feeds()
            if item.feedQualifiers.contains("east") { feeds.east = true }
            else if item.feedQualifiers.contains("west") { feeds.west = true }
            else { feeds.plain = true }
            feedsByScope[key, default: [:]][item.sourceKey] = feeds
        }
        let settled = Set(feedsByScope.filter { _, sources in
            sources.values.contains { $0.east } && sources.values.contains { $0.plain && $0.west }
                && !sources.values.contains { $0.plain && $0.east }
        }.keys)
        guard !settled.isEmpty else { return }
        for index in descriptors.indices where descriptors[index].feedQualifiers.contains("east") {
            guard let key = scope(descriptors[index]), settled.contains(key) else { continue }
            descriptors[index].dropEastLabel(name: coastlessName(descriptors[index]))
        }
    }

    /// The compact name without its coast (`disneyjreast`, `disneyjrwest`).
    private static func coastlessName(_ item: ChannelDescriptor) -> String {
        for coast in ["east", "west"] where item.feedQualifiers.contains(coast) && item.compactName.hasSuffix(coast) {
            let name = String(item.compactName.dropLast(coast.count))
            if !name.isEmpty { return name }
        }
        return item.compactName
    }

    /// Network, city and dial number name one station. When every row that adds a call sign adds the same one, the rows
    /// without it (`FOX 10 PHOENIX`) are that station too, and so match a row that gives only the call sign (`FOX (KSAZ)`).
    private static func shareCallSigns(_ descriptors: inout [ChannelDescriptor]) {
        var keysByMarket: [String: Set<String>] = [:]
        for item in descriptors where item.isMergeable {
            if let market = item.marketMergeKey, let key = item.callSignMergeKey { keysByMarket[market, default: []].insert(key) }
        }
        for index in descriptors.indices where descriptors[index].callSignMergeKey == nil && descriptors[index].callSign == nil {
            guard let market = descriptors[index].marketMergeKey, let keys = keysByMarket[market], keys.count == 1 else { continue }
            descriptors[index].callSignMergeKey = keys.first
        }
    }

    /// Finds groups that hold one-show channels without saying so (`CINEMA TV SHOWS`): most of their names are titles that
    /// other rows label 24/7.
    private static func markShowGroups(_ descriptors: inout [ChannelDescriptor]) {
        let titles = Set(descriptors.lazy.filter { $0.kind == .showLoop }.map(\.compactName))
        guard !titles.isEmpty else { return }
        var counts: [String: (rows: Int, shows: Int)] = [:]
        func key(_ item: ChannelDescriptor) -> String { item.sourceKey + "|" + item.channel.categories.joined(separator: "|") }
        for item in descriptors where item.kind == .linear {
            counts[key(item), default: (0, 0)].rows += 1
            if titles.contains(item.compactName) { counts[key(item), default: (0, 0)].shows += 1 }
        }
        for index in descriptors.indices where descriptors[index].kind == .linear {
            guard let count = counts[key(descriptors[index])], count.rows >= 10, count.shows * 2 >= count.rows else { continue }
            descriptors[index].isInShowGroup = true
        }
    }

    private static func contradicts(
        _ lhs: ChannelDescriptor,
        _ rhs: ChannelDescriptor,
        collapseWithinProvider: Bool
    ) -> Bool {
        if !collapseWithinProvider && lhs.sourceKey == rhs.sourceKey { return true }
        if lhs.isAdult != rhs.isAdult { return true }
        if let left = lhs.language, let right = rhs.language, left != right { return true }
        if lhs.kind == .showLoop, rhs.kind == .showLoop { return lhs.loopMergeKey == nil || lhs.loopMergeKey != rhs.loopMergeKey }
        if lhs.kind == .showLoop || rhs.kind == .showLoop {
            // A one-show FAST channel is a loop too. A linear channel is one only if just the group called it a loop:
            // `24/7: DAVE` is a show, `DAVE` a channel.
            let (loop, other) = lhs.kind == .showLoop ? (lhs, rhs) : (rhs, lhs)
            // Three words or more, or a title that also runs as a FAST channel, can only be the show.
            guard loop.isLoopByGroupOnly ? LiveTVCallSignData.networks[loop.compactName] == nil
                : other.isInShowGroup || other.semanticTokens.count >= 3 || (loop.isFastTitle && !loop.sharesChannelName),
                  loop.compactName == other.compactName, other.plusShift == nil,
                  loop.country == other.country || !(nationalFormats.contains(loop.compactName) || (loop.sharesChannelName && !other.isInShowGroup)) else { return true }
            let left = lhs.language ?? lhs.country.flatMap(defaultLanguage(forCountry:))
            return left != rhs.language ?? rhs.country.flatMap(defaultLanguage(forCountry:))
        }
        if lhs.kind == .radio || rhs.kind == .radio { return true }
        if lhs.kind == .event || rhs.kind == .event { return true }
        // A country read only from a guide ID does not split one full name between lists that state no country.
        let statesNoCountry = [lhs, rhs].allSatisfy { $0.country == nil || $0.countryIsFromStationID }
            && lhs.placelessName != nil && lhs.placelessName == rhs.placelessName
        if statesNoCountry, lhs.semanticTokens.count >= 2 { return lhs.isAdult != rhs.isAdult }
        if let lc = lhs.country, let rc = rhs.country, lc != rc { return true }
        let sharedCountry = lhs.country ?? rhs.country
        let effectiveLeftLang = lhs.language ?? sharedCountry.flatMap(defaultLanguage(forCountry:))
        let effectiveRightLang = rhs.language ?? sharedCountry.flatMap(defaultLanguage(forCountry:))
        if let ll = effectiveLeftLang, let rl = effectiveRightLang, ll != rl { return true }
        if lhs.plusShift != rhs.plusShift { return true }
        if lhs.feedQualifiers != rhs.feedQualifiers { return true }
        // `KUAN` and `KUAN-LD` are one station; `KUAN-TV` and `KUAN-LD` are two.
        if let lcs = lhs.callSign, let rcs = rhs.callSign, lcs != rcs,
           lcs.prefix(4) != rcs.prefix(4) || min(lcs.count, rcs.count) > 4 { return true }
        if !sameAffiliate(lhs, rhs), !lhs.places.isEmpty, !rhs.places.isEmpty, lhs.places != rhs.places { return true }
        if let ls = lhs.stationStem, let rs = rhs.stationStem, ls != rs, !isSameStationMisspelled(ls, rs), !(spellsName(ls, of: lhs) && spellsName(rs, of: rhs)),
           !sameAffiliate(lhs, rhs),
           lhs.canonicalMergeKey == nil || lhs.canonicalMergeKey != rhs.canonicalMergeKey || identifyDifferentStations(lhs, rhs) {
            return true
        }
        if !namesCompatible(lhs, rhs) { return true }
        return false
    }

    /// Lists often tag a row with a neighbour's guide ID (`AMC PLUS` as `AMC.us`), so under one full name two IDs matter only
    /// when the name itself is shared by several stations: a bare network, or IDs that name different cities.
    private static func identifyDifferentStations(_ lhs: ChannelDescriptor, _ rhs: ChannelDescriptor) -> Bool {
        guard let left = lhs.stationStem, let right = rhs.stationStem else { return false }
        if lhs.places.isEmpty, lhs.country == "US" || lhs.country == "CA" {
            if isBroadcastCallSign(left), isBroadcastCallSign(right) { return true }
        }
        guard let leftCity = city(in: left), let rightCity = city(in: right) else { return false }
        return leftCity != rightCity
    }

    private static func isBroadcastCallSign(_ stem: String) -> Bool {
        guard let first = stem.first, "kwc".contains(first), stem.prefix(4).count == 4, stem.prefix(4).allSatisfy(\.isLetter) else { return false }
        return ["", "tv", "dt", "cd", "ld", "lp"].contains(String(stem.dropFirst(4).filter(\.isLetter)))
    }

    private static let compactCities: [String] = LiveTVGazetteer.usMarkets.union(LiveTVGazetteer.canadaCities)
        .map { $0.filter(\.isLetter) }.filter { $0.count >= 5 }.sorted { ($0.count, $0) > ($1.count, $1) }

    private static func city(in stem: String) -> String? {
        compactCities.first { stem.hasSuffix($0) }
    }

    /// Two rows of one licensed station. A dial number written on both must agree, so subchannels stay apart.
    private static func sameAffiliate(_ lhs: ChannelDescriptor, _ rhs: ChannelDescriptor) -> Bool {
        if let market = lhs.marketMergeKey, market == rhs.marketMergeKey { return true }
        guard let key = lhs.callSignMergeKey, key == rhs.callSignMergeKey else { return false }
        guard let left = lhs.dialNumber, let right = rhs.dialNumber else { return true }
        return left == right
    }

    /// Many four-letter words look like a call sign (`WNBA`, `WELT`). It identifies a station only when written as one:
    /// in brackets, with a broadcast suffix, or beside the network it carries.
    private static func isCorroborated(callSign: String, network: String, in name: String) -> Bool {
        let sign = callSign.lowercased()
        guard network != sign else { return false }
        if LiveTVCallSignData.networks[network] != nil { return true }
        let escaped = NSRegularExpression.escapedPattern(for: String(sign.prefix(4)))
        return name.lowercased().range(
            of: "[(\\[]\\s*\(escaped)|\(escaped)-?(?:tv|dt|cd|ld|lp)\\d?(?![a-z0-9])", options: .regularExpression) != nil
    }

    /// Whether a station ID merely spells the row's own name (`TNTSport4`, `TNTSports4TV`). Two such IDs that differ are two
    /// spellings of one channel; an ID naming anything else (`CBLT` on `CBC`) is evidence of a particular station.
    private static func spellsName(_ stem: String, of item: ChannelDescriptor) -> Bool {
        func tokens(_ text: String) -> [String] { extractSemanticTokens(from: text).tokens }
        func fold(_ text: String) -> String {
            text.replacingOccurrences(of: #"(?<=[a-z]{3})s(?=\d|$)"#, with: "", options: .regularExpression)
        }
        let name = fold(item.semanticTokens.joined().filter { $0.isLetter || $0.isNumber })
        let written = fold(tokens(stem).joined())
        guard name.count >= 3 else { return written == name }
        guard let range = written.range(of: name) else { return false }
        let extra = written.replacingCharacters(in: range, with: "")
        return extra.isEmpty || semanticFillerTokens.contains(extra) || placeholderStationStems.contains(extra)
    }

    private struct StationBucketKey: Hashable {
        let sourceKey: String
        let stationStem: String
    }

    /// Drops `stationStem` / `stationMergeKey` for any `(sourceKey, stationStem)` pair that a
    /// provider reuses across 3+ mutually incompatible channel names (e.g., catch-all or
    /// placeholder EPG IDs like `TS`, `01TV.fr`, `FOXSports.us`, or `3ABN.us`).
    private static func stripPoisonedProviderStationIDs(_ descriptors: inout [ChannelDescriptor]) {
        var buckets: [StationBucketKey: [Int]] = [:]
        for index in descriptors.indices {
            let item = descriptors[index]
            guard item.isMergeable, item.kind != .showLoop, let stem = item.stationStem else { continue }
            buckets[StationBucketKey(sourceKey: item.sourceKey, stationStem: stem), default: []].append(index)
        }
        for (_, indices) in buckets where indices.count >= 3 {
            var representatives: [Int] = []
            var seenTokens = Set<[String]>()
            var poisoned = false
            for idx in indices {
                guard seenTokens.insert(descriptors[idx].semanticTokens).inserted else { continue }
                if !representatives.contains(where: { namesCompatible(descriptors[$0], descriptors[idx]) }) {
                    representatives.append(idx)
                    if representatives.count >= 3 {
                        poisoned = true
                        break
                    }
                }
            }
            if poisoned {
                for idx in indices {
                    descriptors[idx].stationStem = nil
                    descriptors[idx].stationMergeKey = nil
                }
            }
        }
    }

    /// Strict name-compatibility guard preventing mis-tagged provider EPG IDs from bridging
    /// distinct channels (e.g., `CBBC` tagged `BBC1.uk`, `Sky Sports Darts` tagged `SkySportsF1.uk`,
    /// `Sky Sports Main Events` tagged `SkySportsNews.uk`, `Tennis Channel Plus 9` tagged
    /// `TennisChannel.us`, `Utsav Plus` vs `Utsav Gold`, or regional vs national feeds).
    private static func namesCompatible(_ lhs: ChannelDescriptor, _ rhs: ChannelDescriptor) -> Bool {
        if lhs.normalizedBaseName == rhs.normalizedBaseName { return true }
        if !lhs.compactName.isEmpty, lhs.compactName == rhs.compactName { return true }
        if sameAffiliate(lhs, rhs) { return true }
        if lhs.semanticTokens == rhs.semanticTokens { return true }
        guard lhs.numericTokens == rhs.numericTokens else { return false }

        let lhsHasPlus = lhs.semanticTokens.contains { $0.hasSuffix("+") }
        let rhsHasPlus = rhs.semanticTokens.contains { $0.hasSuffix("+") }
        guard lhsHasPlus == rhsHasPlus else { return false }

        let lhsJoined = lhs.semanticTokens.joined()
        let rhsJoined = rhs.semanticTokens.joined()
        if !lhsJoined.isEmpty && lhsJoined == rhsJoined { return true }

        if lhs.slashVariants.contains(where: { $0 == rhs.semanticTokens || $0.joined() == rhsJoined }) {
            return true
        }
        if rhs.slashVariants.contains(where: { $0 == lhs.semanticTokens || $0.joined() == lhsJoined }) {
            return true
        }

        var rhsCounts: [String: Int] = [:]
        for token in rhs.semanticTokens { rhsCounts[token, default: 0] += 1 }
        var unmatchedLeft: [String] = []
        for token in lhs.semanticTokens {
            if let count = rhsCounts[token], count > 0 {
                rhsCounts[token] = count - 1
            } else {
                unmatchedLeft.append(token)
            }
        }
        var lhsCounts: [String: Int] = [:]
        for token in lhs.semanticTokens { lhsCounts[token, default: 0] += 1 }
        var unmatchedRight: [String] = []
        for token in rhs.semanticTokens {
            if let count = lhsCounts[token], count > 0 {
                lhsCounts[token] = count - 1
            } else {
                unmatchedRight.append(token)
            }
        }

        if unmatchedLeft.isEmpty && unmatchedRight.isEmpty { return true }
        guard !unmatchedLeft.isEmpty && !unmatchedRight.isEmpty else { return false }

        if unmatchedLeft.joined() == unmatchedRight.joined() { return true }

        // Acronym match: e.g. `PL` <-> `Premier League`, `NG` <-> `National Geographic`.
        if unmatchedLeft.count == 1 && unmatchedRight.count >= 2,
           unmatchedLeft[0].count >= 2,
           unmatchedLeft[0] == String(unmatchedRight.compactMap(\.first)) {
            return true
        }
        if unmatchedRight.count == 1 && unmatchedLeft.count >= 2,
           unmatchedRight[0].count >= 2,
           unmatchedRight[0] == String(unmatchedLeft.compactMap(\.first)) {
            return true
        }

        // 1-to-1 abbreviation / prefix / minor typo match: e.g. `Nat Geo` <-> `National Geographic`,
        // `NewsNet` <-> `News`, `Premiere` <-> `Premier`.
        if unmatchedLeft.count == unmatchedRight.count {
            return zip(unmatchedLeft, unmatchedRight).allSatisfy { tokensRoughlyMatch($0, $1) }
        }
        return false
    }

    private static func tokensRoughlyMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard !lhs.hasSuffix("+") && !rhs.hasSuffix("+") else { return false }
        let minLen = min(lhs.count, rhs.count)
        let maxLen = max(lhs.count, rhs.count)
        if minLen >= 3 && (lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)) { return true }
        // One slip only: two edits already turn one channel into another (`Historia` is not `History`).
        if maxLen >= 6, minLen >= 5, lhs.first == rhs.first {
            return levenshteinDistance(lhs, rhs, limit: 1) <= 1
        }
        return false
    }

    /// `skysportspremierleague` and `skysportspremiereleague`: one letter added to a long station id is a slip, not another
    /// station. The names still have to agree. Digits, short ids and a changed letter stay different stations.
    private static func isSameStationMisspelled(_ lhs: String, _ rhs: String) -> Bool {
        min(lhs.count, rhs.count) >= 12 && abs(lhs.count - rhs.count) == 1
            && lhs.filter(\.isNumber) == rhs.filter(\.isNumber) && levenshteinDistance(lhs, rhs, limit: 1) == 1
    }

    private static func levenshteinDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if abs(a.count - b.count) > limit { return limit + 1 }
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            var rowMin = curr[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                if curr[j] < rowMin { rowMin = curr[j] }
            }
            if rowMin > limit { return limit + 1 }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }

    // MARK: - Winner Ranking & EPG Sharing

    private static func channelPrecedes(
        _ lhs: ChannelDescriptor,
        _ rhs: ChannelDescriptor,
        priorityRank: [String: Int],
        programsByChannelID: [String: [LiveTVPrototypeProgram]],
        measuredQuality: LiveChannelMeasuredQualityStore?,
        unhealthyChannelIDs: Set<String>,
        now: Date
    ) -> Bool {
        let lHealthy = !unhealthyChannelIDs.contains(lhs.channel.id)
        let rHealthy = !unhealthyChannelIDs.contains(rhs.channel.id)
        if lHealthy != rHealthy { return lHealthy }

        let lScore = qualityScore(for: lhs, measuredQuality: measuredQuality)
        let rScore = qualityScore(for: rhs, measuredQuality: measuredQuality)
        if lScore != rScore { return lScore > rScore }

        let lPriority = priorityRank[lhs.sourceKey] ?? Int.max
        let rPriority = priorityRank[rhs.sourceKey] ?? Int.max
        if lPriority != rPriority { return lPriority < rPriority }

        let lHasCurrentEPG = hasCurrentOrUpcomingPrograms(programsByChannelID[lhs.channel.id], now: now)
        let rHasCurrentEPG = hasCurrentOrUpcomingPrograms(programsByChannelID[rhs.channel.id], now: now)
        if lHasCurrentEPG != rHasCurrentEPG { return lHasCurrentEPG }

        return (lhs.sourceKey, lhs.channel.id) < (rhs.sourceKey, rhs.channel.id)
    }

    private static func qualityScore(
        for descriptor: ChannelDescriptor,
        measuredQuality: LiveChannelMeasuredQualityStore?
    ) -> (tier: Int, certified: Int, nonBackup: Int, extras: Int) {
        let channel = descriptor.channel
        let tags = descriptor.parsedTags
        let key = channel.qualityKey
        let measured = measuredQuality?.label(sourceID: key.sourceID, channelID: key.channelID)
        let certified4K = measuredQuality?.isCertified4K(sourceID: key.sourceID, channelID: key.channelID) ?? false

        let tier: Int
        if certified4K || measured == .ultraHD {
            tier = 85
        } else if let measured {
            switch measured {
            case .ultraHD: tier = 85
            case .fullHD: tier = 65
            case .hd: tier = 45
            case .sd: tier = 15
            }
        } else if tags.contains(.k8) {
            tier = 90
        } else if tags.contains(.k4) || tags.contains(.uhd) {
            tier = 75
        } else if tags.contains(.fhd) {
            tier = 55
        } else if tags.contains(.hd) {
            tier = 35
        } else if channel.name.range(of: #"(?i)(?:^|[\s(\[])sd(?:$|[\s)\]])"#, options: .regularExpression) != nil {
            tier = 15
        } else {
            tier = 25
        }

        var extras = 0
        if tags.contains(.hdr) { extras += 4 }
        if tags.contains(where: { if case .fps(let rate) = $0 { return rate >= 50 }; return false }) { extras += 2 }
        if tags.contains(.raw) { extras += 1 }

        return (tier, certified4K ? 1 : 0, descriptor.isBackup ? 0 : 1, extras)
    }

    private static func pickGuideDonor(
        from ranked: [ChannelDescriptor],
        programsByChannelID: [String: [LiveTVPrototypeProgram]],
        priorityRank: [String: Int],
        now: Date
    ) -> (donorID: String?, programs: [LiveTVPrototypeProgram]) {
        let candidates = ranked.compactMap { descriptor -> (descriptor: ChannelDescriptor, programs: [LiveTVPrototypeProgram])? in
            let programs = programsByChannelID[descriptor.channel.id] ?? []
            guard !programs.isEmpty else { return nil }
            return (descriptor, programs)
        }
        guard !candidates.isEmpty else { return (nil, []) }
        let winner = candidates.min { lhs, rhs in
            let lCurrent = hasCurrentOrUpcomingPrograms(lhs.programs, now: now)
            let rCurrent = hasCurrentOrUpcomingPrograms(rhs.programs, now: now)
            if lCurrent != rCurrent { return lCurrent }
            let lPriority = priorityRank[lhs.descriptor.sourceKey] ?? Int.max
            let rPriority = priorityRank[rhs.descriptor.sourceKey] ?? Int.max
            if lPriority != rPriority { return lPriority < rPriority }
            if lhs.programs.count != rhs.programs.count { return lhs.programs.count > rhs.programs.count }
            return lhs.descriptor.channel.id < rhs.descriptor.channel.id
        }
        guard let winner else { return (nil, []) }
        let sortedPrograms = winner.programs.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
        return (winner.descriptor.channel.id, sortedPrograms)
    }

    private static func hasCurrentOrUpcomingPrograms(_ programs: [LiveTVPrototypeProgram]?, now: Date) -> Bool {
        guard let programs else { return false }
        return programs.contains { $0.end > now }
    }

    private static func canonicalLogicalID(
        for items: [ChannelDescriptor],
        primary: LiveTVPrototypeChannel
    ) -> String {
        let country = items.compactMap(\.country).first
        let defaultLang = country.flatMap(defaultLanguage(forCountry:))
        let explicitNonDefaultLang = items.compactMap(\.language).first { $0 != defaultLang }
        let langSuffix = explicitNonDefaultLang.map { "|lang:\($0)" } ?? ""
        if items.allSatisfy({ $0.kind == .showLoop }), let loopKey = items.compactMap(\.loopMergeKey).sorted().first {
            return "logical:\(loopKey)"
        }
        if let stationKey = items.compactMap(\.stationMergeKey).sorted().first {
            return "logical:\(stationKey)\(langSuffix)"
        }
        if let canonicalKey = items.compactMap(\.canonicalMergeKey).sorted().first {
            return "logical:\(canonicalKey)\(langSuffix)"
        }
        if let loopKey = items.compactMap(\.loopMergeKey).sorted().first {
            return "logical:\(loopKey)\(langSuffix)"
        }
        return primary.id
    }

    // MARK: - Near-Miss Reporting (Optional Audit Aid)

    private static func computeNearMisses(
        descriptors: [ChannelDescriptor],
        groups: [[Int]]
    ) -> [LiveTVChannelDeduplicationNearMiss] {
        var groupByIndex = [Int](repeating: 0, count: descriptors.count)
        for (number, members) in groups.enumerated() { for index in members { groupByIndex[index] = number } }
        var byBase: [String: [Int]] = [:]
        for index in descriptors.indices {
            let item = descriptors[index]
            guard item.isMergeable, !item.compactName.isEmpty else { continue }
            byBase[item.compactName, default: []].append(index)
        }
        var misses: [LiveTVChannelDeduplicationNearMiss] = []
        var seenPairs = Set<String>()
        for (base, indices) in byBase.sorted(by: { $0.key < $1.key }) where indices.count > 1 {
            for i in 0..<indices.count {
                for j in (i + 1)..<indices.count {
                    let a = indices[i], b = indices[j]
                    guard groupByIndex[a] != groupByIndex[b] else { continue }
                    let lhs = descriptors[a], rhs = descriptors[b]
                    guard lhs.sourceKey != rhs.sourceKey else { continue }
                    let reason = separationReason(lhs, rhs)
                    let pairKey = "\(base)|\(min(lhs.sourceKey, rhs.sourceKey))|\(max(lhs.sourceKey, rhs.sourceKey))|\(reason.prefix { $0 != "(" })"
                    guard seenPairs.insert(pairKey).inserted else { continue }
                    misses.append(LiveTVChannelDeduplicationNearMiss(
                        baseName: base,
                        leftSource: lhs.sourceKey,
                        leftName: LiveTVGuideSnapshot.clean(lhs.channel.name),
                        rightSource: rhs.sourceKey,
                        rightName: LiveTVGuideSnapshot.clean(rhs.channel.name),
                        reason: reason
                    ))
                    if misses.count >= 5_000 { return misses }
                }
            }
        }
        return misses
    }

    private static func separationReason(_ lhs: ChannelDescriptor, _ rhs: ChannelDescriptor) -> String {
        if lhs.country != rhs.country {
            return "country(\(lhs.country ?? "nil") vs \(rhs.country ?? "nil"))"
        }
        let left = lhs.language ?? lhs.country.flatMap(defaultLanguage(forCountry:))
        if left != rhs.language ?? rhs.country.flatMap(defaultLanguage(forCountry:)) {
            return "language(\(lhs.language ?? "nil") vs \(rhs.language ?? "nil"))"
        }
        if lhs.plusShift != rhs.plusShift {
            return "shift(\(lhs.plusShift ?? "none") vs \(rhs.plusShift ?? "none"))"
        }
        if lhs.feedQualifiers != rhs.feedQualifiers {
            return "feedQualifier(\(lhs.feedQualifiers.sorted()) vs \(rhs.feedQualifiers.sorted()))"
        }
        if lhs.callSign != rhs.callSign {
            return "callSign(\(lhs.callSign ?? "nil") vs \(rhs.callSign ?? "nil"))"
        }
        if lhs.places != rhs.places {
            return "region(\(lhs.places.joined(separator: "-")) vs \(rhs.places.joined(separator: "-")))"
        }
        if lhs.stationStem != rhs.stationStem {
            return "stationID(\(lhs.stationStem ?? "nil") vs \(rhs.stationStem ?? "nil"))"
        }
        if lhs.kind != rhs.kind { return "kind(\(lhs.kind) vs \(rhs.kind))" }
        return "unplacedOrGeneric(\(lhs.canonicalMergeKey ?? "nil") vs \(rhs.canonicalMergeKey ?? "nil"))"
    }

    // MARK: - Normalization Helpers

    private static func defaultLanguage(forCountry code: String) -> String? {
        switch code {
        case "CA", "US", "GB", "AU", "NZ", "IE": "EN"
        case "FR": "FR"
        case "DE", "AT": "DE"
        case "ES", "MX": "ES"
        case "IT": "IT"
        case "PT", "BR": "PT"
        case "NL": "NL"
        case "JP": "JA"
        default: nil
        }
    }

    private static let genericOnlyNames: Set<String> = [
        "news", "sports", "movies", "music", "kids", "live", "tv", "channel", "hd", "4k", "uhd", "radio", "ppv", "event"
    ]

    private static let qualityWords: Set<String> = [
        "uhd", "fhd", "hd", "sd", "4k", "8k", "hdr10", "hdr", "hevc", "h264", "h265", "raw", "backup", "bk", "vip", "lq"
    ]
    private static let posix = Locale(identifier: "en_US_POSIX")

    private static func folded(_ text: String) -> String {
        text.utf8.allSatisfy { $0 < 0x80 }
            ? text.lowercased()
            : text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
    }

    static func normalizeBaseName(_ cleaned: String, country: String?) -> String {
        var tokens: [String] = []
        var current = ""
        // Tokens inside the open bracket, so a bracketed call sign or one-letter feed mark can be dropped whole.
        var bracketStart: Int?
        func flush() {
            if !current.isEmpty { tokens.append(current); current = "" }
        }
        for character in folded(cleaned) {
            switch character {
            case "&": flush(); tokens.append("and")
            case "'", "’", "`", "*": continue
            case "(", "[": flush(); bracketStart = tokens.count
            case ")", "]":
                flush()
                if let start = bracketStart, start > 0, start < tokens.count {
                    let inner = tokens[start...].joined()
                    let isMark = inner.count == 1 && inner.allSatisfy(\.isLetter)
                    if isMark || isBracketedCallSign(inner) { tokens.removeSubrange(start...) }
                }
                bracketStart = nil
            default:
                if character.isLetter || character.isNumber || character == "+" { current.append(character) } else { flush() }
            }
        }
        flush()

        var kept: [String] = []
        for (index, token) in tokens.enumerated() {
            if qualityWords.contains(token) || isPictureSize(token) { continue }
            let next = index + 1 < tokens.count ? tokens[index + 1] : ""
            if token == "fps" || (next == "fps" && token.allSatisfy(\.isNumber)) { continue }
            if token.hasSuffix("fps"), token.dropLast(3).allSatisfy(\.isNumber) { continue }
            if token == "h", next == "264" || next == "265" { continue }
            if token == "264" || token == "265", index > 0, tokens[index - 1] == "h" { continue }
            kept.append(token)
        }
        if let country, kept.count > 1, let last = kept.last {
            let countryWords: [String: Set<String>] = ["CA": ["canada", "ca"], "US": ["usa", "us"], "GB": ["uk", "gb"]]
            if countryWords[country]?.contains(last) == true { kept.removeLast() }
            // `GLOBAL VANCOUVER/BC`
            let provinces: Set<String> = ["bc", "ab", "sk", "mb", "on", "qc", "nb", "ns", "nl", "pe"]
            if country == "CA", kept.count > 2, provinces.contains(last), LiveTVGazetteer.canadaCities.contains(kept[kept.count - 2]) {
                kept.removeLast()
            }
        }
        return kept.joined(separator: " ")
    }

    private static func isPictureSize(_ token: String) -> Bool {
        (4...5).contains(token.count) && (token.last == "p" || token.last == "i") && token.dropLast().allSatisfy(\.isNumber)
    }

    private static func isBracketedCallSign(_ text: String) -> Bool {
        guard let first = text.first, "kwc".contains(first), text.count >= 4 else { return false }
        guard text.prefix(4).allSatisfy(\.isLetter) else { return false }
        let suffix = text.dropFirst(4)
        return suffix.isEmpty || ["tv", "dt", "cd", "ld", "lp"].contains { suffix.hasPrefix($0) && suffix.dropFirst(2).allSatisfy(\.isNumber) }
    }

    /// The name with spacing, plurals and number words settled (`SKY MIX DOCS 1`, `SKYMIX DOCS ONE`), apart from its filler words.
    private static func compactIdentity(of normalized: String) -> (name: String, filler: String) {
        var words = extractSemanticTokens(from: normalized, keepingFiller: true).tokens
        let hasArticle = words.count > 1 && words[0] == "the"
        if hasArticle { words.removeFirst() }
        // `CHANNEL 4SEVEN`, `4SEVEN`; but `CHANNEL 4` needs its first word.
        if words.count > 2, words[0] == "channel" { words.removeFirst() }
        // `HOLLYWOOD SUITE 00'`, `HOLLYWOOD SUITE 2000S`
        if words.count > 2, let last = words.last, last == "00" { words[words.count - 1] = "2000" }
        // `MIKE & MOLLY`, `MIKE MOLLY`; `70'`, `70S`
        if words.count > 2 { words = words.enumerated().filter { $0.offset == 0 || $0.element != "and" }.map(\.element) }
        words = words.enumerated().filter { index, word in
            guard word == "s", index > 1 else { return true }
            let decade = words[index - 1]
            return !((decade.count == 2 || decade.count == 4) && decade.hasSuffix("0") && decade.allSatisfy(\.isNumber))
        }.map(\.element)
        // ITV's regions are written both `ITV GRANADA` and `ITV 1 GRANADA`.
        if words.count > 2, words[0] == "itv", words[1] == "1" || words[1] == "one" { words.remove(at: 1) }
        let optional: Set<String> = ["tv", "channel", "network"]
        // A leading `TV` belongs to the name: `TV Nova` and `Nova TV` are different channels.
        guard let first = words.first, !optional.contains(first) else { return (joined(words), "") }
        let name = words.filter { !optional.contains($0) }
        // Without its second word a short name is too common to match on (`Super TV`, `ABC TV`).
        // An article makes it a name again: `THE FIRST TV`, `THE FIRST`.
        let isNamed = hasArticle && words.last == "tv" && !genericOnlyNames.contains(first) && !genericOnlyNames.contains(first + "s")
        guard name.count > 1 || first.count >= 6 || isNamed else { return (joined(words), "") }
        return (joined(name), words.filter(optional.contains).joined(separator: "+"))
    }

    /// Joined without spaces, except between two numbers (`1 1` is not `11`).
    private static func joined(_ words: [String]) -> String {
        var text = ""
        for word in words {
            if text.last?.isNumber == true, word.first?.isNumber == true { text += "." }
            text += word
        }
        return text
    }

    private static func loopTitleParts(_ title: String) -> (key: String, year: String?, version: String?) {
        // `MARTIN 1992-1997` is the whole run of the show.
        let undated = title.replacingOccurrences(
            of: #"\s*\(?\b(?:19|20)\d\d\s*[-–]\s*(?:19|20)\d\d\)?\s*$"#, with: "", options: .regularExpression)
        var words = normalizeBaseName(undated.nonEmpty ?? title, country: nil).split(separator: " ").map(String.init)
        var year: String?
        var version: String?
        // Only a year in brackets dates the show; `COMEDY MOVIES 2021` is a different selection.
        if let last = words.last, words.count > 1, last.count == 4, last.allSatisfy(\.isNumber), title.contains("(\(last))") {
            year = last
            words.removeLast()
        }
        if words.count > 1, ["the", "a", "an"].contains(words[0]) { words.removeFirst() }
        if words.count > 2 { words = words.enumerated().filter { $0.offset == 0 || $0.element != "and" }.map(\.element) }
        // `MASTERCHEF USA` names the version itself.
        let versions = ["us": "US", "usa": "US", "uk": "GB", "au": "AU", "australia": "AU", "canada": "CA"]
        if words.count > 1, let last = words.last, let country = versions[last], nationalFormats.contains(joined(Array(words.dropLast()))) {
            version = country
            words.removeLast()
        }
        return (joined(words), year, version)
    }

    /// Shows with separate national versions under one title.
    private static let nationalFormats: Set<String> = [
        "office", "shameless", "ghosts", "houseofcards", "beinghuman", "skins", "queerasfolk", "topgear", "bigbrother",
        "celebritybigbrother", "loveisland", "masterchef", "kitchennightmares", "hellskitchen", "apprentice", "xfactor",
        "voice", "survivor", "familyfeud", "firstdates", "undercoverboss", "wifeswap", "antiquesroadshow", "gogglebox",
        "rupaulsdragrace", "drunkhistory", "marriedatfirstsight", "dealornodeal", "lawandorder", "traitors", "inbetweeners"
    ]

    private static let usStates: Set<String> = [
        "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl", "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me", "md",
        "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh", "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri", "sc", "sd",
        "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi", "wy"
    ]

    /// Reads `ABC 2 BATON ROUGE LA` as network, number and city.
    private static func market(normalized: String, callSign: String?) -> (network: String, number: String?, city: String)? {
        var words = normalized.split(separator: " ").map(String.init)
        // `ABC30 FRESNO`
        if let first = words.first, let digit = first.firstIndex(where: \.isNumber), digit != first.startIndex,
           first[digit...].allSatisfy(\.isNumber) {
            words.replaceSubrange(0...0, with: [String(first[..<digit]), String(first[digit...])])
        }
        guard words.count >= 2, let network = LiveTVCallSignData.networks[words.removeFirst()] else { return nil }
        var number: String?
        if let first = words.first, first.count <= 2, first.allSatisfy(\.isNumber) {
            number = String(Int(first) ?? 0)
            words.removeFirst()
        }
        // `FOX NET [PANAMA CITY FL]`
        if words.count > 1, words[0] == "net" { words.removeFirst() }
        if let callSign { words.removeAll { $0 == callSign.lowercased() } }
        if words.count > 2, words.suffix(2) == ["d", "c"] { words.removeLast(2) }
        if words.count > 1, let last = words.last, usStates.contains(last) || last == "dc" { words.removeLast() }
        let city = words.joined(separator: " ")
        // With a dial number the rest of the name only has to agree; without one it must be a known market.
        let isKnown = number != nil ? !city.isEmpty && !city.contains(where: \.isNumber) : LiveTVGazetteer.usMarkets.contains(city)
        return isKnown ? (network, number, city) : nil
    }

    private static let scheduledSlotRegex = try? NSRegularExpression(
        pattern: #"\d\s*[:|\-]\s*$|^\s*:\s*[A-Z]+\s+\d+\s*$|\bvs?\b.*\d{1,2}(?:[:.]\d{2}|\s?[ap]m)|\d\s*[:|\-].*\bvs?\b"#,
        options: .caseInsensitive)

    /// A numbered slot that carries whatever fixture is on (`NCAAF 17:`, `UEFA - 08 Lech vs Celtic 5:45 PM`). The same number
    /// carries different games on different providers.
    private static func isScheduledSlot(_ name: String) -> Bool {
        guard name.utf8.contains(where: { (0x30...0x39).contains($0) }) else { return false }
        return scheduledSlotRegex?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    private static let placeholderStationStems: Set<String> = [
        "ts", "0", "none", "null", "na", "unknown", "dummy", "default",
        "placeholder", "test", "noepg", "epg", "tv", "hd", "sd", "fhd", "uhd", "4k"
    ]

    private static let semanticFillerTokens: Set<String> = [
        "tv", "channel", "network", "the", "hq", "uk", "us", "usa", "ca", "canada", "gb"
    ]

    private static let numberWordMap: [String: String] = [
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
        "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10"
    ]

    private static let singularTokenMap: [String: String] = [
        "sports": "sport", "events": "event", "movies": "movie", "hits": "hit",
        "premiere": "premier", "premieres": "premier", "classics": "classic",
        "originals": "original", "documentaries": "documentary", "kids": "kid",
        "darts": "dart"
    ]

    private static func semanticTokenInfo(
        cleaned: String,
        normalizedBaseName: String,
        country: String?
    ) -> (tokens: [String], numbers: [String], slashVariants: [[String]]) {
        let base = extractSemanticTokens(from: normalizedBaseName)
        var variants: [[String]] = []
        if cleaned.contains("/") {
            let parts = cleaned.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count >= 2 {
                let firstNorm = normalizeBaseName(parts[0], country: country)
                let firstTokens = extractSemanticTokens(from: firstNorm).tokens
                if !firstTokens.isEmpty {
                    variants.append(firstTokens)
                }
                let prefixWords = parts[0].split(whereSeparator: \.isWhitespace).dropLast()
                if !prefixWords.isEmpty {
                    let prefix = prefixWords.joined(separator: " ")
                    for tail in parts.dropFirst() where !tail.isEmpty {
                        let combinedNorm = normalizeBaseName("\(prefix) \(tail)", country: country)
                        let combinedTokens = extractSemanticTokens(from: combinedNorm).tokens
                        if !combinedTokens.isEmpty && !variants.contains(combinedTokens) {
                            variants.append(combinedTokens)
                        }
                    }
                }
            }
        }
        return (base.tokens, base.numbers, variants)
    }

    private static func extractSemanticTokens(
        from normalized: String, keepingFiller: Bool = false
    ) -> (tokens: [String], numbers: [String]) {
        var expanded: [String] = []
        for rawToken in normalized.split(separator: " ") {
            let token = String(rawToken)
            if token == "+" {
                expanded.append(token)
                continue
            }
            let hasTrailingPlus = token.hasSuffix("+")
            let body = hasTrailingPlus ? String(token.dropLast()) : token
            let pieces = splitLetterDigitBoundaries(body)
            for (idx, piece) in pieces.enumerated() {
                var mapped = numberWordMap[piece] ?? singularTokenMap[piece] ?? piece
                if hasTrailingPlus && idx == pieces.count - 1 {
                    mapped += "+"
                }
                expanded.append(mapped)
            }
        }
        let filtered = keepingFiller ? expanded : expanded.filter { !semanticFillerTokens.contains($0) }
        let finalTokens = filtered.isEmpty ? expanded : filtered
        let numbers = finalTokens.filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        return (finalTokens, numbers)
    }

    private static func splitLetterDigitBoundaries(_ token: String) -> [String] {
        guard !token.isEmpty else { return [] }
        var pieces: [String] = []
        var current = ""
        var prevIsDigit: Bool?
        for ch in token {
            let isDigit = ch.isNumber
            if let prev = prevIsDigit, prev != isDigit, !current.isEmpty {
                pieces.append(current)
                current = ""
            }
            current.append(ch)
            prevIsDigit = isDigit
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static func canonicalStationStem(of guideID: String) -> String? {
        let trimmed = guideID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !LiveTVGuideStationIndex.isPlaceholderID(trimmed),
              !trimmed.contains("://"),
              !trimmed.contains("|"),
              !trimmed.contains(where: \.isWhitespace) else {
            return nil
        }
        // Require a structured XMLTV station ID ending in a country TLD (e.g. `.ca`, `.us`,
        // `.uk`, `.us2`, optionally `@HD`) or standard domain suffix (`.com`/`.org`/`.net`).
        // Free-form vendor labels (`TS`, `0`, `US-CNN`, `ca.starz1-east`) are not cross-provider
        // station IDs and fall back cleanly to canonical name + place + qualifier matching.
        let structuredPattern = #"\.(?:[A-Za-z]{2}\d*|com|org|net)(?:@[^\s|]+)?$"#
        guard trimmed.range(of: structuredPattern, options: .regularExpression) != nil else {
            return nil
        }
        let beforeAt = trimmed.split(separator: "@", maxSplits: 1).first.map(String.init) ?? trimmed
        let withoutRegion = beforeAt.replacingOccurrences(
            of: #"\.(?:[A-Za-z]{2}\d*|com|org|net)$"#,
            with: "",
            options: .regularExpression
        ).replacingOccurrences(
            // `TNT.Sports.1.HD.uk` is the station `TNTSports1.uk`; only a separated quality word is dropped.
            of: #"[._-](?:HD|FHD|UHD|SD|4K)$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        let folded = withoutRegion.lowercased().filter { $0.isLetter || $0.isNumber }
        guard folded.count >= 2, !placeholderStationStems.contains(folded) else { return nil }
        return folded
    }

    private static let stationCountryRegex = try? NSRegularExpression(pattern: #"\.([A-Za-z]{2})(?:\d+)?(?:@|$)"#)
    private static let callSignRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Z0-9])([KW][A-Z]{3}|C[BFIHJK][A-Z]{2})(?:-(?:TV|DT\d?))?(?![A-Z0-9])"#)

    private static func stationCountryCode(in guideID: String) -> String? {
        guard let match = stationCountryRegex?.firstMatch(in: guideID, range: NSRange(guideID.startIndex..., in: guideID)),
              let range = Range(match.range(at: 1), in: guideID) else { return nil }
        let code = guideID[range].uppercased()
        return code == "UK" ? "GB" : code
    }

    private static func explicitCallSign(in name: String) -> String? {
        let upper = name.uppercased()
        guard let regex = callSignRegex else { return nil }
        let nonCallSigns: Set<String> = [
            "KIDS", "KING", "WEST", "WINE", "WILD", "WIRE", "WORK", "LIFE",
            "CLUB", "CHEF", "CINE", "CITY", "CAFE", "COOL", "CASH", "CAST"
        ]
        for match in regex.matches(in: upper, range: NSRange(upper.startIndex..., in: upper)) {
            guard let range = Range(match.range(at: 1), in: upper) else { continue }
            let token = String(upper[range])
            // `CBS 10 WACO TX (KWTX)`: the first one is the city.
            if !nonCallSigns.contains(token), !LiveTVGazetteer.usMarkets.contains(token.lowercased()) { return token }
        }
        return nil
    }

    private static let feedByWord: [String: String] = [
        "east": "east", "eastern": "east", "west": "west", "pacific": "west", "mountain": "mountain", "central": "central",
        "atlantic": "atlantic", "alaska": "alaska", "hawaii": "hawaii", "international": "international"
    ]

    /// The feed words in a name and its station ID. A brand's own word (`Comedy Central`, `Sky Atlantic`) needs no exception:
    /// every row of that channel carries it, so the sets still agree.
    private static func feedQualifiers(in name: String, stationID: String?, isAffiliate: Bool) -> Set<String> {
        func scan(_ text: String) -> Set<String> {
            let words = text.lowercased().split { !$0.isLetter }.map(String.init)
            // `MID WEST` and `NORTH EAST` are regions, not the West or East feed.
            return Set(words.indices.compactMap { index in
                index > 0 && ["mid", "north", "south"].contains(words[index - 1]) ? nil : feedByWord[words[index]]
            })
        }
        let named = scan(name)
        // A local station's ID gives its area: `CBS (WMBD) Central Illinois`.
        guard let stationID, !isAffiliate else { return named }
        var stated = scan(stationID)
        // `HBOWest.us` runs the feed into the name. Elsewhere such an ending is usually a region (`ITVWest.uk`).
        if stationID.range(of: #"(?<!mid|north|south)west\.(?:us|ca)\d*$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            stated.insert("west")
        }
        // Guides label the default national feed "Eastern"; only a name that says East means a separate feed.
        if !named.contains("east") { stated.remove("east") }
        return named.union(stated)
    }

    // `DRAMA +1`, `DRAMA+1`, `DRAMA + 1`, `E4plus1`; not `Sky Sport+ 1`, where the plus belongs to the brand.
    private static let shiftRegex = try? NSRegularExpression(
        pattern: #"(?:\+|(?<=\s)\+\s*|plus\s?)([1-3])(?![0-9])(?:\s?h(?:r|our)?s?\b)?"#, options: .caseInsensitive)

    private static func plusShift(in name: String, stationID: String?) -> String? {
        let combined = "\(name) \(stationID ?? "")".lowercased()
        guard combined.contains("+") || combined.contains("plus"),
              let match = shiftRegex?.firstMatch(in: combined, range: NSRange(combined.startIndex..., in: combined)),
              let range = Range(match.range(at: 1), in: combined) else { return nil }
        return "+\(combined[range])"
    }

    private static func removingShift(_ name: String) -> String {
        shiftRegex?.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: " ") ?? name
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
