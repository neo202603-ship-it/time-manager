# Concepts

Shared domain vocabulary for this project — entities, named processes, and status concepts with project-specific meaning. Seeded with core domain vocabulary, then accretes as ce-compound and ce-compound-refresh process learnings; direct edits are fine. Glossary only, not a spec or catch-all.

## Application lifecycle diagnostics

### App Session

One diagnostics-start-to-termination lifetime of TimeManager, normally launch-to-termination for an already-onboarded user, for which the app records start, completion, version, and termination outcome so the next launch can distinguish a completed exit from an interrupted one.

### Orderly Shutdown

The user-initiated termination process that stops new UI updates, waits for coordinated background work, flushes activity persistence, completes the App Session, and only then asks macOS to terminate the app.

### Emergency Shutdown

The bounded fallback used after macOS has already begun synchronous process termination; it stops accepting activity results, avoids joining work that may depend on the blocked UI executor, performs best-effort persistence, attempts to complete the App Session, and bounds the synchronous callback's wait to a fixed time budget.

An Emergency Shutdown may leave canceled work unfinished. Results that arrive after the shutdown boundary are invalid and must not publish state or create persisted activity.
