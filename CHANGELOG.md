# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

### Security
- Scoped stored receiver and time-limit exemption passwords in Keychain per normalized host (`password@<host>`, `exemptionPassword@<host>`) with one-time migration of legacy global keys, preventing credentials saved for one receiver from being sent to other hosts picked from Favorites or Receiver Finder.

### Fixed
- Wrote M4A recordings using a fragmented `AVAssetWriter` (`movieFragmentInterval = 10 s`) so completed fragments remain playable if iOS terminates the app while recording in the background.
- Stopped writing Keychain credentials on every keystroke; password edits now commit on submit, focus loss, sheet dismiss, or connect, with explicit Clear buttons so backspacing cannot accidentally delete a saved password.
- Displayed session-limit disconnects in a persistent informational banner (`info.circle`) instead of red error styling.
- Added a confirmation alert before switching receivers from Favorites or Receiver Finder while a recording is in progress.
- Switched waterfall reconnect retries from a fixed 10 s interval to capped exponential backoff (10 s → 20 s → 40 s → 60 s, resetting on success or server change).
- Moved blocking `getaddrinfo` resolution in `URLSessionKiwiTransport` off the Swift cooperative thread pool into `Task.detached`.
