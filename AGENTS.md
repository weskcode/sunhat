# Repository instructions

## iOS deployment and simulator policy

The deployment floor for owned iOS targets is iOS 26.0. Keep any higher explicit
minimum when required by the app. Use existing iOS 27.0 simulators for normal
tests and an existing iOS 26.0 runtime for deployment-floor checks.

Never download, install, restore, boot, or test iOS 18 or older simulator runtimes.
Do not run broad platform downloads, accept Xcode runtime-install prompts, or
install an old runtime to repair warnings or reproduce historical test evidence.
A missing destination blocks that check. Report it instead of fetching a runtime
or falling back to an older OS. Installing any other runtime requires named
approval of the exact version. Reuse devices; device creation, cloning, deletion,
and erasure require the owner's named approval. Pin test destinations to the
installed OS and use `-parallel-testing-enabled NO` to prevent test-device clones.

## Owner rulings

Recorded 2026-12-07 for the performance-audit fixes:

- Background weather refresh is scheduled at launch, on each return to the
  foreground, and after onboarding grants notifications. It runs only while
  notifications are allowed.
- Weather history storage stays as is. History reads skip forecast rows, but
  stored samples keep their forecast children until a deliberate storage change.
- Performance work must not change visuals. Verify each affected screen with
  before-and-after screenshots.

Recorded 2026-12-07 for App Store readiness:

- No skip before a system permission prompt in onboarding. After a denial,
  onboarding offers "Continue Without Notifications".
- No review gating: the system review prompt is requested directly; the
  Settings "Rate SunHat" row opens the App Store write-review page.
- Google Mobile Ads starts only after the UMP consent step and only when
  consent allows ad requests; ads are limited to a general content rating.
- `google.com` stays out of `NSPrivacyTrackingDomains` so the consent form can
  load without tracking permission.
- WeatherKit attribution shows the Apple Weather mark plus a visible "Other
  data sources" link, with a text fallback.
- Visual work beyond defect fixes needs a design audit with 2–3 named options
  first.
- The every-fifth-open notification alert offers only "Continue" before the
  system prompt; its "Open Settings" variant keeps "Not Now".
- Tracking (ATT) is requested only after the consent step, and only when
  consent allows ads.

Recorded 2026-12-20 for the quiet-hours time-zone fix:

- Quiet hours are stored as minutes after local midnight in
  `quietHoursStartMinutes` and `quietHoursEndMinutes`. Both default to `nil`,
  which marks a row from an older build.
- The legacy `quietHoursStart` and `quietHoursEnd` date columns stay in the
  store unused. Removing them is a deliberate storage change.
- The first launch after the update reads each legacy date in the phone's
  current time zone, then saves minutes.
- The data export keeps the `quiet_hours_start` and `quiet_hours_end` keys.
  Their values are local clock times such as `22:00`.
