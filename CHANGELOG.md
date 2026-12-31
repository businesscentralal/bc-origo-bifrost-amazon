# Changelog

## [Unreleased]

- #4: the Icelandic keyword guard accepts an app with AL but no message types; a declared message type without KeywordsLbl still fails, also in a hidden folder. Port of maventa#2. No new object IDs.

- #2: the Alpaca v2.11 container wait no longer hangs when Test reconnects to the container Default already started. A live app-info answer skips the replayed log, which does not contain `Ready for connections!`. Otherwise Test fails after 10 minutes (5 with no new log line) and Default after 20 minutes (10 with no new log line), with a clear message. Port of iceland#394. No new object IDs.

### Maintenance

- #6: the build runs CodeCop and UICop on the app and the test app, and the test app no longer switches off AA rules. No AL objects changed.

## [28.0.0.0] - 2026-11-05

- Initial scaffold
