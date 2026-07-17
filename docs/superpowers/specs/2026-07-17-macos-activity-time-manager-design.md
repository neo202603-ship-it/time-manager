# macOS Activity Time Manager Design

## Goal

Build a lightweight native macOS menu bar app that automatically measures active app and website usage, classifies each activity as productive, unproductive, or neutral, and presents useful daily and seven-day summaries. The first version runs entirely on the user's Mac and requires no account or cloud service.

## Product Decisions

- Target macOS only and use native SwiftUI and AppKit.
- Start automatically at login and track in the background until paused.
- Detect the active Safari or Chrome domain, not only the browser application.
- Provide default classifications that users can override permanently.
- Store all activity and rules locally.
- Exclude periods with at least five minutes of keyboard and pointer inactivity.
- Show a compact card-based menu bar summary and a separate detailed window.
- Include today and trailing seven-day statistics. Notifications and blocking are outside the first version.

## User Experience

### First Run

The onboarding flow explains what is collected and why before requesting browser automation access. It also offers login-item registration. The app states explicitly that it stores app identity, website domain, classification, and timestamps, but never page content, page titles, keystrokes, screenshots, or typed text.

If browser automation access is denied, onboarding completes successfully and explains that browser activity will be measured only at the application level. The user can retry the permission flow later from Settings.

### Menu Bar Popover

The chosen card-based layout shows:

- Tracking state and the currently active app or domain.
- Today's productive and unproductive time.
- Today's productivity score.
- A compact time-of-day activity timeline.
- The most-used apps and domains.
- Controls to pause or resume tracking and open the detailed window.

The productivity score is `productive classified time / (productive time + unproductive time) * 100`. Neutral and idle time do not affect the score. If no productive or unproductive time exists, the score is displayed as unavailable rather than zero.

### Detailed Window

The detailed window contains three destinations:

1. **Today:** app and domain totals plus a chronological activity timeline.
2. **Week:** the current day and previous six local calendar days, with daily scores, daily totals, and most-used items.
3. **Rules:** searchable classification rules with controls to mark an item productive, unproductive, or neutral.

Changing a rule immediately reclassifies matching historical activity so all visible totals remain consistent. The raw activity identity is retained independently of its current classification.

## Default Classification

Rules match stable identities rather than display names:

- Applications match by bundle identifier.
- Websites match by normalized registrable domain when available and by normalized host otherwise.
- A user rule overrides a bundled default rule.
- A domain rule overrides the enclosing browser application's rule.
- Unknown applications and domains are neutral.

Initial productive examples include Codex, Xcode, Terminal, Visual Studio Code, and GitHub. Initial unproductive examples include YouTube, Netflix, Instagram, and TikTok. The implementation plan must define the exact bundle identifiers and domains in a versioned default-rule fixture rather than relying on localized application names.

## Architecture

### ActivityMonitor

Polls the frontmost application every five seconds through macOS workspace APIs. It owns the lifecycle of the current activity interval but delegates browser context, idle detection, classification, and persistence to focused components.

### BrowserContextProvider

When Safari or Chrome is frontmost, requests the active tab URL through the browser's supported Apple Events interface and reduces it to a domain. It must not persist or log the full URL. Other browsers fall back to application-level tracking in the first version.

### IdleDetector

Measures time since the last relevant keyboard or pointer event. Once inactivity reaches five minutes, it closes the activity interval at the timestamp of the last input, preventing the five-minute threshold itself from being counted as active time. Tracking resumes with a new interval after input returns.

### ClassificationEngine

Resolves an activity identity against user rules and bundled defaults using the documented precedence order. It exposes classification independently from storage and UI so rule behavior can be unit tested.

### ActivityStore

Persists activity intervals, classification rules, and app settings in a local SQLite-backed store. An interval contains a stable app identity, optional domain, start time, end time, and source metadata needed for diagnostics. Classification is computed from current rules rather than permanently embedded as the sole source of truth.

### StatisticsService

Aggregates intervals by local calendar boundaries into daily totals, productivity scores, application and domain totals, and timeline buckets. Calculations use actual elapsed time and split intervals that cross midnight.

### MenuBarUI and DetailUI

SwiftUI views observe tracking state and computed statistics. The menu bar popover stays compact; the detailed window owns exploration and rule editing. Neither view performs monitoring or aggregation itself.

### LoginItemManager

Uses the supported macOS Service Management API to register or remove the app as a login item and reports the actual system state in Settings.

## Data Flow

The normal flow is:

`frontmost app -> optional browser domain -> idle check -> activity identity -> interval persistence -> rule classification -> statistics -> UI`

When the stable activity identity remains unchanged, the monitor extends the open interval. It closes the interval when the app or domain changes, tracking pauses, idle time begins, the system sleeps, the date boundary is crossed, or the app terminates. Wake and resume always start a new interval.

## Privacy and Permissions

- All data remains on the Mac; there is no analytics or network synchronization.
- Safari and Chrome domain detection uses the minimum Apple Events automation permission required by macOS.
- Active application and idle-time detection must avoid screen recording and Accessibility permission unless implementation validation proves an OS-version-specific requirement. If an extra permission becomes necessary, the implementation must stop and update this design before adding it.
- Logs redact full URLs and contain no page titles or user-entered content.
- Users can pause tracking and delete all stored activity from Settings. Destructive deletion requires confirmation.

## Failure Handling

- If browser automation is denied or temporarily fails, record the browser application without a domain and show a non-blocking status explanation.
- If a browser is unsupported, use application-level tracking without repeatedly prompting.
- If persistence fails temporarily, retain a small bounded in-memory queue and retry. On queue overflow, discard the oldest pending interval and surface a local diagnostic state rather than growing memory indefinitely.
- On sleep, logout, termination, or tracking pause, close the current interval immediately.
- Measure interval duration with a monotonic clock and use wall-clock timestamps only for calendar placement. Reject any interval whose persisted start and end cannot be reconciled after a system clock change.
- A failure in one provider must not crash or stop the monitoring loop.

## Testing and Acceptance Criteria

### Unit Tests

- User, domain, app, bundled-default, and unknown-rule precedence.
- Productivity scores with productive, unproductive, neutral, and empty inputs.
- Five-minute idle cutoff using the last-input timestamp.
- Interval splitting across local midnight and daylight-saving changes.
- Domain normalization without retaining full URLs.

### Integration Tests

- App and domain transitions close one interval and open exactly one successor.
- Pausing, sleeping, waking, and resuming produce no overlapping intervals.
- Editing a rule re-aggregates existing activity.
- Persistence retry remains bounded and preserves interval ordering.

### Manual Acceptance

1. Launch at login and verify tracking starts without opening the detailed window.
2. Use Codex, then YouTube in Safari and Chrome, and verify their default classifications and durations.
3. Remain idle for more than five minutes and verify the idle tail is excluded.
4. Deny browser automation access and verify the browser is still recorded at app level.
5. Change YouTube's rule and verify today and week totals update immediately.
6. Pause tracking and verify no activity is stored until resume.

During a 30-minute release-build run after a five-minute warm-up, the app must average less than 1% CPU, remain below 100 MB resident memory, and grow by less than 10 MB. The implementation plan must provide the repeatable measurement command or procedure used on the development Mac.

## Scope Boundaries

The first version does not include Windows support, iCloud or server sync, accounts, team reporting, notifications, website blocking, focus sessions, page-title analysis, AI classification, or browsers beyond Safari and Chrome. These can be considered only after real usage validates the core tracker.
