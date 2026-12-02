# TODO

- [ ] App: Liquid Glass channel panel shows too few Upcoming programmes (A&E Canada 16941 showed 1).
      Suspect LiveTVGlassChannelPanelLayout.upcomingRoom/reservedHeight (Sources/FeatureLiveTV/Glass/LiveTVGlassPanelLogic.swift)
      reserves worst-case space (2-line title, 3-line description, providers line) so upcomingRows drops rows.
      Confirm against guide data; size from actual content (max 6); regression test in GlassPanelLogicTests; simulator screenshot.
