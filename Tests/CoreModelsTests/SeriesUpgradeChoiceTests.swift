import Testing
@testable import CoreModels

@Suite("SeriesUpgradeChoice")
struct SeriesUpgradeChoiceTests {
    private let episode = MediaItem(id: "e1", title: "Pilot", kind: .episode)

    @Test func episodeComesFirstThenAllSeasonsThenSeasons() {
        let choices = SeriesUpgradeChoice.choices(episode: episode, seasons: [0, 1, 2], seriesEligible: true)
        #expect(choices == [
            .episode(episode), .scope(.allSeasons),
            .scope(.season(0)), .scope(.season(1)), .scope(.season(2)),
        ])
    }

    @Test func ineligibleEpisodeIsOmitted() {
        let choices = SeriesUpgradeChoice.choices(episode: nil, seasons: [1], seriesEligible: true)
        #expect(choices == [.scope(.allSeasons), .scope(.season(1))])
    }

    @Test func ineligibleSeriesLeavesOnlyTheEpisode() {
        let choices = SeriesUpgradeChoice.choices(episode: episode, seasons: [1], seriesEligible: false)
        #expect(choices == [.episode(episode)])
    }
}
