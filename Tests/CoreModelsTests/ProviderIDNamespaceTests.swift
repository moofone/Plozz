import XCTest
import CoreModels

final class ProviderIDNamespaceTests: XCTestCase {
    func testLookupPreservesAliasPriorityAndSkipsEmptyValues() {
        var ids = ["TheMovieDb": " 42 ", "TMDB ID": " 43 ", "TMDb": " 44 "]
        XCTAssertEqual(ids.providerID(.tmdb), "44")
        ids["TMDb"] = " \n "
        XCTAssertEqual(ids.providerID(.tmdb), "43")
        ids["TMDB ID"] = ""
        XCTAssertEqual(ids.providerID(.tmdb), "42")
        XCTAssertNil(ids.providerID(.imdb))
    }

    func testLookupPreservesFirstValidNormalizedSpelling() throws {
        let ids = ["TMDb": "41", "T-M-D-B": "42", "tmdb": " \n ", "TheMovieDb": "43"]
        let expected = try XCTUnwrap(ids.first {
            ["TMDb", "T-M-D-B"].contains($0.key)
        }?.value)
        XCTAssertEqual(ids.providerID(.tmdb), expected)
        XCTAssertEqual(ids.normalizedProviderIDs["tmdb"], expected)
    }

    func testNamespacesRetainCasePunctuationAndUnicodeNormalization() {
        for namespace in ProviderIDNamespace.allCases {
            let punctuated = namespace.canonicalKey.uppercased().map(String.init).joined(separator: "-")
            let ids = [punctuated: " \t123\n", "Unrelated": "ignored"]
            XCTAssertEqual(ids.providerID(namespace), "123", namespace.rawValue)
        }
        let ids = ["Wetra\u{212A}r": " 73 ", "TM\u{200D}Db": "74", "IMDb": "tt75"]
        XCTAssertEqual(ids.providerID(.wetrakr), "73")
        XCTAssertEqual(ids.providerID(.tmdb), "74")
        XCTAssertEqual(ids.providerID(.imdb), "tt75")
        XCTAssertNil(["\u{0130}mdb": "tt76"].providerID(.imdb))
        XCTAssertEqual(
            ["A-\u{00C9}\u{0662}": " value ", "Ignored": "\n"].normalizedProviderIDs,
            ["a\u{00E9}\u{0662}": "value"]
        )
    }

    func testMergeMissingProviderIDsPreventsDuplicateCaseAndAliasVariants() {
        var ids = ["Tmdb": "502", "AniList": "100"]
        ids.mergeMissingProviderIDs(from: [
            "tmdb": "999",
            "themoviedb": "888",
            "anilist": "200",
            "imdb": "tt0063951",
            "Tvdb": "  76119  ",
            "Empty": "   "
        ])
        XCTAssertEqual(ids.providerID(.tmdb), "502")
        XCTAssertEqual(ids.providerID(.aniList), "100")
        XCTAssertEqual(ids.providerID(.imdb), "tt0063951")
        XCTAssertEqual(ids.providerID(.tvdb), "76119")
        XCTAssertNil(ids["tmdb"], "Lowercase duplicate must not be inserted alongside canonical Tmdb")
        XCTAssertNil(ids["themoviedb"], "Alias duplicate must not be inserted alongside canonical Tmdb")
        XCTAssertNil(ids["anilist"], "Lowercase duplicate must not be inserted alongside canonical AniList")
        XCTAssertNil(ids["Empty"])
    }

    func testProviderIDLookupDeterministicallyPrefersCanonicalKey() {
        let ids = ["tmdb": "999", "Tmdb": "502"]
        XCTAssertEqual(ids.providerID(.tmdb), "502")
    }

    func testMediaItemMergerAndRelatedTitleDoNotInsertDuplicateCaseProviderIDs() {
        let primary = MediaItem(
            id: "jf:1", title: "Sesame Street", kind: .series, productionYear: 1969,
            providerIDs: ["Tmdb": "502"], sourceAccountID: "jf"
        )
        let iptv = MediaItem(
            id: "iptv:1", title: "Sesame Street", kind: .series, productionYear: 1969,
            providerIDs: ["tmdb": "999", "imdb": "tt0063951"], sourceAccountID: "iptv"
        )
        let merged = MediaItemMerger.mergeGroup([primary, iptv])
        XCTAssertEqual(merged.providerID(.tmdb), "502")
        XCTAssertNil(merged.providerIDs["tmdb"])
        XCTAssertEqual(merged.providerID(.imdb), "tt0063951")

        let a = RelatedTitle(title: "Sesame Street", year: 1969, kind: .series, relation: .recommendation,
                             providerIDs: ["Tmdb": "502"], source: .tmdb)
        let b = RelatedTitle(title: "Sesame Street", year: 1969, kind: .series, relation: .recommendation,
                             providerIDs: ["tmdb": "999", "tvdb": "76119"], source: .tmdb)
        let collapsed = RelatedTitle.collapsingDedupeGroup([a, b])
        XCTAssertEqual(collapsed.providerIDs.providerID(.tmdb), "502")
        XCTAssertNil(collapsed.providerIDs["tmdb"])
        XCTAssertEqual(collapsed.providerIDs.providerID(.tvdb), "76119")
    }

    func testPlexGuidIdentityLookupIsCaseInsensitive() {
        let item = MediaItem(
            id: "plex:1", title: "Show", kind: .series,
            providerIDs: ["plexguid": "  plex://show/5d9c086c  "]
        )
        XCTAssertTrue(MediaItemIdentity.hasStrongRetargetIdentity(item))
        XCTAssertEqual(item.providerID(.plexGuid), "plex://show/5d9c086c")
    }

    func testPositiveIntProviderIDRejectsZeroNegativeAndNonNumericValues() {
        XCTAssertEqual(["Tmdb": " 502 "].positiveIntProviderID(.tmdb), 502)
        XCTAssertEqual(["tmdb": "1"].positiveIntProviderID(.tmdb), 1)
        XCTAssertNil(["Tmdb": "0"].positiveIntProviderID(.tmdb))
        XCTAssertNil(["Tmdb": "-42"].positiveIntProviderID(.tmdb))
        XCTAssertNil(["Tmdb": "abc"].positiveIntProviderID(.tmdb))
        XCTAssertNil(["Tmdb": "   "].positiveIntProviderID(.tmdb))
    }

    func testCanonicalIMDbIDNormalizesUppercaseAndRejectsMalformedValues() {
        XCTAssertEqual(["Imdb": "TT0133093"].canonicalIMDbID(), "tt0133093")
        XCTAssertEqual(["imdb": " tt0063951 "].canonicalIMDbID(), "tt0063951")
        XCTAssertEqual(["SeriesImdb": "Tt0903747"].canonicalIMDbID(.seriesImdb), "tt0903747")
        XCTAssertNil(["Imdb": "tt"].canonicalIMDbID())
        XCTAssertNil(["Imdb": "ttabc"].canonicalIMDbID())
        XCTAssertNil(["Imdb": "0133093"].canonicalIMDbID())
        XCTAssertNil(["Imdb": "0"].canonicalIMDbID())
    }

    func testMediaDeepLinkNormalizesUppercaseIMDbPrefix() throws {
        let link = try XCTUnwrap(MediaDeepLink.parse(try XCTUnwrap(URL(string: "plozz://imdb/TT0133093"))))
        XCTAssertEqual(link.target, .catalog(namespace: "imdb", id: "tt0133093", kind: nil))
    }
}
