# Serialize session scans on one queue

All session scanners now run on a single serial queue (`AgentManager.scanQueue`) behind a coalescing gate. The scan bodies keep mutable caches (WorkBuddy / DuMate database URLs, stamps and last results) without locks; two overlapping scans let one thread release a cached `URL` while the other was reading it, which over-released a `CFURL` and silently killed the app (crash reports 2026-12-02 and four on 2026-12-04, all faulting in `duMateDatabaseURL()` / `scanDuMateSessions()`).

Keeping the concurrent global queue and locking each cache was rejected: those caches are an implementation detail of the scan pipeline, not state the rest of the app needs. One serial queue removes the whole class of race instead of asking every future scanner to remember a lock. Registry state that genuinely is written from other threads (Qoder hooks, conversation owners) keeps its own queue/lock.

## Consequences

- A scan request that arrives while a scan is running is dropped; the next timer tick (1–3 s) picks it up. Do not add a path that bypasses `scanForSessions()` or assume two scans can run at once.
- Verified with `CODER_ISLAND_STRESS_SCAN=1` under Thread Sanitizer: the pre-fix build reports a race, the fixed build reports none.