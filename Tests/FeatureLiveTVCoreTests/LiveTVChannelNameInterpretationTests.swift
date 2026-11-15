import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelNameInterpretationTests: XCTestCase {
    private typealias Name = LiveTVChannelNameInterpretation
    private typealias Kind = LiveTVChannelNameInterpretation.Kind

    /// Every annotation as `(original text, kind, removed)`.
    private func annotations(_ raw: String) -> [String] {
        let name = Name(raw)
        return name.annotations.map { "\(name.token($0))=\($0.kind)\($0.isRemovedFromDisplay ? "" : " visible")" }
    }

    func testSpecExamplesKeepTheStationNameAndUnsupportedText() {
        let cases: [(String, String)] = [
            ("UK| ## NOW TV SPORT ᵁᴴᴰ ³⁸⁴⁰ᴾ ##", "NOW TV SPORT ³⁸⁴⁰ᴾ"),
            ("## NOW TV ENTERTAINMENT ᴴᴰ/ᴿᴬᵂ ##", "NOW TV ENTERTAINMENT"),
            ("## PARAMOUNT+ ORIGINAL ᴿᴬᵂ ⁶⁰ᶠᵖˢ ##", "PARAMOUNT+ ORIGINAL"),
            ("AFR| CANAL+ VIP HD/4K", "CANAL+ VIP"),
            ("4K| RELAX ᵁᴴᴰ ³⁸⁴⁰ᴾ ☼", "RELAX ³⁸⁴⁰ᴾ"),
            ("Film4 ⁺¹", "Film4 ⁺¹"),
            ("HBO East HD", "HBO East"),
            ("##### SPORTS #####", "SPORTS"),
            ("UK| ★ TNT SPORTS 1 ᴴᴰ ★", "TNT SPORTS 1"),
            ("Comedy Central (ᴴᴰ)", "Comedy Central"),
            ("ꜱᴋʏ ɴᴇᴡꜱ ʀᴀᴡ", "ꜱᴋʏ ɴᴇᴡꜱ")
        ]
        for (raw, display) in cases {
            let name = Name(raw)
            XCTAssertEqual(name.displayName, display, raw)
            XCTAssertEqual(name.raw, raw)
            XCTAssertEqual(Name(name.displayName).displayName, display, "Cleaning \(raw) twice changes nothing more.")
            XCTAssertEqual(name, Name(raw), "Deterministic.")
        }
    }

    func testAnnotationsCarryTheirOriginalTextAndMeaning() {
        XCTAssertEqual(annotations("UK| ## NOW TV SPORT ᵁᴴᴰ ³⁸⁴⁰ᴾ ##"), [
            "UK|=countryHint(\"gb\")", "##=decoration", "ᵁᴴᴰ=qualityClaim(\"UHD\")",
            "³⁸⁴⁰ᴾ=unresolved visible", "##=decoration"
        ])
        XCTAssertEqual(annotations("## NOW TV ENTERTAINMENT ᴴᴰ/ᴿᴬᵂ ##"), [
            "##=decoration", "ᴴᴰ/ᴿᴬᵂ=qualityClaim(\"HD\")", "ᴴᴰ/ᴿᴬᵂ=feedLabel(\"RAW\")", "##=decoration"
        ])
        XCTAssertEqual(annotations("AFR| CANAL+ VIP HD/4K"), [
            "AFR|=geographicGroupHint(\"africa\")", "HD/4K=qualityClaim(\"HD\")", "HD/4K=qualityClaim(\"4K\")"
        ])
        XCTAssertEqual(annotations("4K| RELAX"), ["4K|=qualityClaim(\"4K\")"])
        XCTAssertEqual(annotations("Film4 ⁺¹"), [], "A timeshift stays part of the name.")
    }

    func testBrandsPunctuationAndOtherScriptsAreNotAnnotations() {
        for raw in [
            "GOLD", "PLUS", "CANAL+", "A&E", "4K Ultra Nature", "HD", "RAW", "24/7 ACTION/ADVENTURE",
            "Sky Sports +1", "Channel 4", "BBC Two", "Қазақстан ғ", "AR: ببساطة 1", "MBC مصر", "VIP GOLD",
            "TV: HOT 8", "FM: Radio 1", "PRIME: 20/20", "Flo (FLSP) 4: 2025 FloMarching Radio",
            "US (ESPN+ 462) | Soccer", "- NO EVENT STREAMING - | 8K EXCLUSIVE", "NBC 6 (WDSU) NEW ORLEANS (H)",
            "★ Star", "#1 Hits", "* Movies", "🇬🇧 News 🇬🇧", ""
        ] {
            XCTAssertEqual(Name(raw).displayName, raw, raw)
            XCTAssertFalse(Name(raw).isDividerCandidate, raw)
        }
    }

    func testQualityClaimsNeverInventDimensionsOrPickTheHighest() {
        XCTAssertEqual(annotations("A HD"), ["HD=qualityClaim(\"HD\")"])
        XCTAssertEqual(annotations("A FULL HD"), ["FULL HD=qualityClaim(\"FHD\")"])
        XCTAssertEqual(annotations("A 1080i"), ["1080i=scanClaim(lines: 1080, interlaced: true)"])
        XCTAssertEqual(annotations("A 2160p"), ["2160p=scanClaim(lines: 2160, interlaced: false)"])
        XCTAssertEqual(annotations("A 3840p"), ["3840p=unresolved visible"])
        XCTAssertEqual(annotations("A 7680P"), ["7680P=unresolved visible"])
        XCTAssertEqual(annotations("A 2K"), ["2K=unresolved visible"])
        XCTAssertEqual(annotations("A DV"), ["DV=unresolved visible"])
        XCTAssertEqual(annotations("A HD/3840p"), ["HD/3840p=unresolved visible"], "One unsupported part keeps the token.")
        XCTAssertEqual(annotations("A SD/HD/4K").count, 3, "Every claim is kept; none wins.")
        XCTAssertEqual(Name("A 3840p UHD").displayName, "A 3840p")
        XCTAssertEqual(Name("A 1234 HD").displayName, "A 1234", "A bare number is a name, not a resolution.")
        XCTAssertEqual(Name("A 1080 HD").displayName, "A 1080")
    }

    func testFrameRateCodecAndRangeClaimsKeepTheProvidersPrecision() {
        XCTAssertEqual(annotations("A 59.94fps"), ["59.94fps=frameRateClaim(\"59.94\")"])
        XCTAssertEqual(annotations("A 23.976FPS"), ["23.976FPS=frameRateClaim(\"23.976\")"])
        XCTAssertEqual(annotations("A 29.97 fps"), ["29.97 fps=frameRateClaim(\"29.97\")"])
        XCTAssertEqual(annotations("A 60 FPS"), ["60 FPS=frameRateClaim(\"60\")"])
        XCTAssertEqual(annotations("A 1080p50"), [
            "1080p50=scanClaim(lines: 1080, interlaced: false)", "1080p50=frameRateClaim(\"50\")"
        ])
        XCTAssertEqual(annotations("A 3840p50"), [], "No grammar for an ambiguous count with a rate.")
        XCTAssertEqual(annotations("A fps"), [])
        XCTAssertEqual(annotations("A 5fps"), [])
        XCTAssertEqual(annotations("A HEVC H.265 x265"), [
            "HEVC=codecClaim(\"hevc\")", "H.265=codecClaim(\"hevc\")", "x265=codecClaim(\"hevc\")"
        ])
        XCTAssertEqual(annotations("A AVC AV1"), ["AVC=codecClaim(\"h264\")", "AV1=codecClaim(\"av1\")"])
        XCTAssertEqual(annotations("A HDR10+ HLG"), ["HDR10+=dynamicRangeClaim(\"HDR10+\")", "HLG=dynamicRangeClaim(\"HLG\")"])
        XCTAssertEqual(annotations("A Dolby Vision"), ["Dolby Vision=dynamicRangeClaim(\"DOLBY VISION\")"])
        XCTAssertEqual(Name("A HD HEVC 60fps RAW").displayName, "A")
    }

    func testOnlyATrailingRunIsRead() {
        XCTAssertEqual(Name("HD Movies HD").displayName, "HD Movies")
        XCTAssertEqual(Name("Sky HD Sports").displayName, "Sky HD Sports", "A claim inside the name stays.")
        XCTAssertEqual(Name("A HD (H)").displayName, "A HD (H)", "Unknown text ends the run.")
        XCTAssertEqual(Name("A HD VIP").displayName, "A HD VIP")
        XCTAssertEqual(Name("A  B   HD").displayName, "A  B", "Spacing inside the name is the provider's.")
        XCTAssertEqual(Name("A [4K]").displayName, "A")
        XCTAssertEqual(Name("A (HD/RAW)").displayName, "A")
    }

    func testGeographyPrefixesStayVisibleWhenTheyCouldBeALanguage() {
        XCTAssertEqual(annotations("US: NBC"), ["US:=countryHint(\"us\")"])
        XCTAssertEqual(annotations("usa | NBC"), ["usa |=countryHint(\"us\")"])
        XCTAssertEqual(annotations("DK: TV 2"), ["DK:=countryHint(\"dk\")"])
        XCTAssertEqual(Name("DK: TV 2").displayName, "TV 2")
        for (raw, country, language) in [("FR| News", "fr", "fr"), ("AR: News", "ar", "ar"), ("CA: TSN", "ca", "ca"),
                                         ("DE│ ARD", "de", "de"), ("ES: La 1", "es", "es")] {
            let name = Name(raw)
            XCTAssertEqual(name.displayName, raw, raw)
            XCTAssertEqual(name.annotations.map(\.kind), [.ambiguousGeography(country: country, language: language)], raw)
            XCTAssertEqual(name.annotations.first.map { String(name.token($0)) }, String(raw.prefix(2)))
        }
        XCTAssertEqual(annotations("EN: News"), [], "A language is not a country.")
        XCTAssertEqual(annotations("ASIA| Star"), ["ASIA|=geographicGroupHint(\"asia\")"])
        XCTAssertEqual(annotations("UK|"), [], "A prefix needs a name after it.")
        XCTAssertEqual(annotations("UK News"), [], "No delimiter, no prefix.")
        XCTAssertEqual(annotations("CA EN: Sportsnet"), [], "Two words are not one prefix.")
    }

    func testWrappersAreDecorationAndOnlyLongOnesSuggestADivider() {
        XCTAssertFalse(Name("## NOW TV SPORT ##").isDividerCandidate)
        XCTAssertTrue(Name("##### SPORTS #####").isDividerCandidate)
        XCTAssertTrue(Name("###### DSTV VIP HD/4K ######").isDividerCandidate)
        XCTAssertEqual(Name("###### DSTV VIP HD/4K ######").displayName, "DSTV VIP")
        XCTAssertEqual(Name("##### DK| VIASAT VIP #####").displayName, "VIASAT VIP", "A prefix inside wrappers.")
        XCTAssertEqual(Name("##### CY| CYTAVISION #####").displayName, "CY| CYTAVISION", "Cyprus or Welsh.")
        XCTAssertEqual(Name("=== Movies ===").displayName, "Movies")
        XCTAssertEqual(Name("## Unmatched").displayName, "## Unmatched")
        XCTAssertEqual(Name("####").displayName, "####", "Nothing but marks is not a wrapped name.")
        XCTAssertEqual(Name("# One #").displayName, "# One #", "A single ASCII mark is punctuation.")
    }

    func testOriginalRangesSurviveCompatibilityFoldingAndComposition() {
        // `ﬁ` folds to two letters and `é` is decomposed: folded offsets would be wrong.
        let raw = "UK| Caf\u{65}\u{301} ﬁlm ＨＤ ⁶⁰ᶠᵖˢ"
        let name = Name(raw)
        XCTAssertEqual(name.displayName, "Caf\u{65}\u{301} ﬁlm")
        XCTAssertEqual(name.annotations.map { String(name.token($0)) }, ["UK|", "ＨＤ", "⁶⁰ᶠᵖˢ"])
        XCTAssertEqual(name.annotations.map(\.kind), [.countryHint("gb"), .qualityClaim("HD"), .frameRateClaim("60")])
    }

    func testOversizedNamesAreLeftUninterpreted() {
        let long = "UK| " + String(repeating: "A ", count: 300) + "HD"
        XCTAssertEqual(Name(long).displayName, long)
        XCTAssertEqual(Name(long).annotations, [])
        let many = "UK| " + (0..<80).map { "W\($0)" }.joined(separator: " ") + " HD"
        XCTAssertEqual(Name(many).displayName, String(many.dropFirst(4)), "The prefix is read; the long run is not.")
    }

    func testTrailingSymbolsAndSuperscriptWordsAreProviderLabels() {
        let cases: [(String, String)] = [
            ("UK: BBC 1 HD ◉", "BBC 1"),
            ("GR: NATIONAL GEOGRAPHIC ᵁᴴᴰ ◉", "NATIONAL GEOGRAPHIC"),
            ("NO: REX ⱽᴵᴾ", "NO: REX"),
            ("NL: ZIGGO SPORT 2 ᵁᴸᵀᴿᴬ ᴿᴬᵂ", "NL: ZIGGO SPORT 2"),
            ("CA: TSN 1 ⁽ᴮᴷ⁾ ᴿᴬᵂ", "CA: TSN 1"),
            // A timeshift, an emoji and small capitals are part of the name.
            ("Film4 ⁺¹", "Film4 ⁺¹"),
            ("beIN SP⚽RTS 9 ⚽", "beIN SP⚽RTS 9 ⚽"),
            ("ꜱᴋʏ ɴᴇᴡꜱ", "ꜱᴋʏ ɴᴇᴡꜱ"),
            ("ᴴᴰ", "ᴴᴰ"),
            ("Sky ◉ News", "Sky ◉ News")
        ]
        for (raw, display) in cases {
            XCTAssertEqual(Name(raw).displayName, display, raw)
        }
    }

    func testNameWithoutGeographyAlsoDropsAPrefixThatCouldBeACountryOrALanguage() {
        let cases: [(String, String)] = [
            ("FR: LIGUE1+ 1 ⱽᴵᴾ ᴴᴰ", "LIGUE1+ 1"),
            ("AR| MBC 1 HD", "MBC 1"),
            ("UK| BBC ONE", "BBC ONE"),
            ("GOLD: FILM BOX PLUS", "GOLD: FILM BOX PLUS"),
            ("TV: Shopping", "TV: Shopping"),
            ("AR MBC 1", "AR MBC 1")
        ]
        for (raw, name) in cases {
            XCTAssertEqual(Name(raw).nameWithoutGeography, name, raw)
        }
    }
}
