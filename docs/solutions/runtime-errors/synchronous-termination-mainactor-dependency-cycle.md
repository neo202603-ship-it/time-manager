---
title: Synchronous termination must not join MainActor-dependent work
date: 2026-07-17
category: runtime-errors
module: TimeManagerApp termination lifecycle
problem_type: runtime_error
component: service_object
symptoms:
  - Posting NSApplication.willTerminateNotification on the main queue could block until the outer timeout.
  - A statistics refresh waiting for MainActor could prevent termination diagnostics from finishing.
  - A polling provider waiting for MainActor could prevent the activity monitor from stopping.
root_cause: thread_violation
resolution_type: code_fix
severity: high
related_components:
  - ActivityMonitor
  - AppLifecycleCoordinator
  - AppSessionLifecycle
tags:
  - macos-termination
  - mainactor
  - swift-concurrency
  - deadlock
  - bounded-shutdown
  - task-cancellation
  - regression-test
---

# Synchronous termination must not join MainActor-dependent work

## Problem

The macOS termination fallback is delivered on the main notification queue and must return synchronously, while the cleanup it initiates is asynchronous. Blocking that callback while joining lifecycle or polling work creates a dependency cycle whenever the joined task must resume on `MainActor`: cleanup waits for the main thread, and the main thread waits for cleanup.

The current observer keeps the synchronous wait explicitly bounded with a detached task, semaphore, and outer timeout (`Sources/TimeManagerApp/AppModel.swift:465-480`). The timeout limits wall-clock delay, but safety comes from keeping MainActor-dependent joins out of the emergency path.

## Symptoms

- Posting `NSApplication.willTerminateNotification` stalled when a statistics refresh was suspended immediately before returning to `MainActor`. The regression test now requires the notification to return in under one second and still record `.systemTermination` (`Tests/TimeManagerAppTests/AppModelTests.swift:480-504`).
- The same stall occurred when the frontmost-app provider was suspended before returning through `MainActor`; the second app-level regression test exercises that path (`Tests/TimeManagerAppTests/AppModelTests.swift:507-528`).
- The normal monitor stop was unsafe for this callback because it cancels and then joins the polling task (`Sources/TimeManagerCore/ActivityMonitor.swift:237-263`). A poll may already be suspended in an asynchronous provider (`Sources/TimeManagerCore/ActivityMonitor.swift:130-184`).

## What Didn't Work

### Joining the full lifecycle coordinator

The orderly shutdown path waits for startup, removes the monitor state handler, joins lifecycle coordination, stops the monitor, and finishes the diagnostic session (`Sources/TimeManagerApp/AppModel.swift:313-338`). Reusing that sequence inside the synchronous termination observer is unsafe. The lifecycle coordinator joins its midnight, refresh, and state-relay workers (`Sources/TimeManagerCore/LifecycleCoordination.swift:90-94`), and the state relay explicitly awaits its worker after cancellation (`Sources/TimeManagerCore/LifecycleCoordination.swift:119-127`). If a worker needs `MainActor`, waiting for it while blocking the main thread closes the cycle.

Cancellation alone does not solve this. `Task.cancel()` is cooperative, and `await task.value` remains unbounded when the task is suspended inside a dependency that cannot make progress.

### Calling the normal monitor stop

Removing the lifecycle join but still calling `ActivityMonitor.stop(flushTimeout:)` left a second cycle. Normal stop cancels the poll loop, flushes persistence, and then awaits the canceled loop (`Sources/TimeManagerCore/ActivityMonitor.swift:248-263`). A provider already suspended on `MainActor` cannot return while the termination observer owns the main thread.

### Canceling without invalidating late results

Skipping the task join is insufficient if a suspended poll may later resume and publish or persist a stale observation. The poller must reject results after every asynchronous provider boundary once the monitor has entered its stopped state (`Sources/TimeManagerCore/ActivityMonitor.swift:130-184`).

## Solution

Use a narrow emergency shutdown path whose reachable dependency graph does not include work that may require the blocked main actor:

1. Observe `NSApplication.willTerminateNotification` on the main queue, start cleanup in `Task.detached`, and bound the synchronous semaphore wait (`Sources/TimeManagerApp/AppModel.swift:465-480`).
2. Remove the monitor state callback before stopping so cleanup cannot enqueue UI publication (`Sources/TimeManagerApp/AppModel.swift:470-474`).
3. Call `ActivityMonitor.emergencyStop`, not normal `stop`. Emergency stop switches to `.stopped`, clears the loop identity, cancels the loop, closes the active interval, and performs only a timeout-bounded writer flush. It deliberately does not await the polling task (`Sources/TimeManagerCore/ActivityMonitor.swift:266-279`).
4. Finish the diagnostic session directly, recording `.systemTermination` after a successful flush and `.persistenceDelayed` after a flush timeout (`Sources/TimeManagerApp/AppModel.swift:472-477`).

The essential shape is:

```swift
let stopped = DispatchSemaphore(value: 0)
Task.detached {
    await monitor.setStateHandler(nil)
    let flushed = await monitor.emergencyStop(flushTimeout: .seconds(3))
    _ = await sessionLifecycle.finish(
        reason: flushed ? .systemTermination : .persistenceDelayed
    )
    stopped.signal()
}
_ = stopped.wait(timeout: .now() + 5)
```

Keep orderly shutdown separate. A user-requested quit awaits the complete coordinated shutdown before asking `NSApplication` to terminate (`Sources/TimeManagerApp/AppModel.swift:341-346`).

## Why This Works

The fix removes both dependency cycles instead of relying on cancellation to break them:

- The main thread waits only for a detached emergency operation with a hard deadline, and that operation does not join the lifecycle coordinator or polling loop (`Sources/TimeManagerApp/AppModel.swift:465-480`).
- Emergency stop changes the monitor state before canceling, clears the current task identity, and never awaits the canceled task (`Sources/TimeManagerCore/ActivityMonitor.swift:266-279`). Its latency therefore depends on the explicit persistence timeout rather than an arbitrary provider continuation.
- If a suspended poll resumes later, the active-mode and cancellation guards reject it before publication or persistence (`Sources/TimeManagerCore/ActivityMonitor.swift:145-184`). The dedicated test releases a blocked poll after emergency shutdown and verifies that no stale activity is saved (`Tests/TimeManagerCoreTests/ActivityMonitorTests.swift:183-210`).
- Session completion still records whether the bounded flush succeeded (`Sources/TimeManagerApp/AppModel.swift:472-477`).

The resulting distinction is intentional: orderly shutdown favors complete coordination and task joins, while synchronous process termination favors bounded best-effort persistence and excludes dependencies that may hop back to the blocked executor.

## Prevention

- Draw the wait graph for any callback that synchronously blocks an executor. No task reachable from the callback may require that executor to resume.
- Do not treat `Task.cancel()` followed by `await task.value` as bounded. Audit every suspension point, especially external providers and `MainActor.run`, before joining a task.
- Keep separate APIs when guarantees differ: a normal stop that joins background work and an emergency stop that invalidates state and performs only bounded persistence (`Sources/TimeManagerCore/ActivityMonitor.swift:237-279`).
- Preserve the three regression layers: lifecycle work waiting on `MainActor`, a polling provider waiting on `MainActor`, and a blocked poll that resumes after emergency shutdown (`Tests/TimeManagerAppTests/AppModelTests.swift:480-528`, `Tests/TimeManagerCoreTests/ActivityMonitorTests.swift:183-210`).
- Assert elapsed time as well as final state. A test that checks only the recorded reason can pass after a long timeout and miss the latency regression.

## Related Issues

- [App session termination diagnostics design](../../superpowers/specs/2026-07-17-app-session-termination-diagnostics-design.md)
- [App session termination diagnostics implementation plan](../../superpowers/plans/2026-07-17-app-session-termination-diagnostics.md) — historical plan; the verified implementation replaces its ordinary stop assumption with the non-joining emergency path described here.
- [Termination diagnostic storage and privacy notes](../../../README.md)
