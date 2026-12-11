# Changelog

## [Unreleased]

- #2: the Alpaca v2.11 container wait no longer hangs when Test reconnects to the container Default already started. A live app-info answer skips the replayed log, which does not contain `Ready for connections!`. Otherwise Test fails after 10 minutes (5 with no new log line) and Default after 20 minutes (10 with no new log line), with a clear message. Port of iceland#394. No new object IDs.

## [28.0.0.0] - 2026-11-05

- Initial scaffold
