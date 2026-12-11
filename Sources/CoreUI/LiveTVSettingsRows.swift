#if canImport(SwiftUI)
import SwiftUI

/// Rows that Settings > Live TV composes across modules: Live TV settings (FeatureSettings) and the sources pane (FeatureLiveTV)
/// each own half of the page, and neither depends on the other.
public extension EnvironmentValues {
    /// The Guide section's Guide sources row, provided by the sources pane.
    @Entry var liveTVGuideSourcesRow: AnyView? = nil
    /// The Schedules Direct page, provided by Live TV settings: one of the guide types under Guide sources > Add a guide.
    @Entry var liveTVSchedulesDirectPage: AnyView? = nil
    /// The Hidden Channels row of Set Up My Channels, provided by Live TV settings.
    @Entry var liveTVHiddenChannelsRow: AnyView? = nil
}
#endif
