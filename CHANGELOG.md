# Changelog

All notable changes to `@gachlab/capacitor-background-geolocation` are tracked
here. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and the project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [5.0.0] - 2026-12-13

### BREAKING

Capacitor 9 release (#76). Apps must be on Capacitor 9, and on iOS 17, to
upgrade.

- **Capacitor 9 required:** peer dependency `@capacitor/core >=9.0.0`.
  `Package.swift` depends on `ionic-team/capacitor` from 9.0.0, without the
  Cordova product.
- **iOS 17 minimum** (was 14). Geofencing now runs on `CLMonitor` only, which
  needs iOS 17; Capacitor 9 itself would allow 16.
- **Android:** `minSdk` 26 and `compileSdk` 37, built with AGP 9.4.1 and
  Gradle 9.8.2. WorkManager goes to 2.11.2, because below 2.10 it relies on
  keep rules that AGP 9's R8 no longer honours.
- **Geofence events are emitted with `retainUntilConsumed`.** A geofence event
  that fires before JS calls `addListener` is now delivered when it does,
  instead of being lost. A listener added late can therefore receive events
  that happened before it existed.

### Changed

- **iOS geofencing moved from the legacy region API to `CLMonitor`.** The
  initial ENTER comes from `.satisfied`. `CLMonitor` diagnostics
  (`conditionUnsupported`, `conditionLimitExceeded`, authorization) now arrive
  as `geofenceError` instead of nothing. Persisted conditions for geofences
  that no longer exist are pruned. Regions registered by earlier versions are
  stopped once at startup.
- **iOS stationary area on `CLMonitor` too.** Leaving it triggers speed
  re-acquisition, as `didExitRegion` did. If the platform refuses the
  condition, rest is still left by the existing distance check on each fix.

### Added

- **Native start-up on launches that never load the WebView.** With the
  Capacitor 9 SwiftUI template the plugin only loads once `CapacitorView` is
  on screen, and a background relaunch for a location event may never put it
  there. The plugin now starts itself natively on `didFinishLaunching`; the
  host app adds nothing.
  - It rebuilds the geofence monitor.
  - With `stopOnTerminate: false`, it resumes a shift that was running, as
    Android already did.
  - Geofence events that arrive with no plugin attached are stored (the newest
    50) and handed to JS at the next load. Android does the same for
    transitions that Play services delivers to a process where the plugin
    never loaded.
- **Android re-registers geofences on boot**, since Play services forgets them
  on reboot.

### Fixed

- **iOS: an EXIT that relaunched the app was dropped.** The set of regions the
  plugin was inside lived in memory only, so after a relaunch the EXIT looked
  like an initial "outside" reading. It, and pending dwells, are now
  persisted. The bug came with the `CLMonitor` migration in this same release
  and never shipped.

### Not verified on a device

The simulator stops monitoring a terminated app, and the iOS 27 simulator
cannot monitor circular geofences at all. So these paths are covered by unit
tests only: the background relaunch with no scene, the native shift resume,
geofencing on iOS 27, and the Android boot re-registration. The geofencing E2E
runs on the iOS 26 simulator.

## [4.1.2] - 2026-11-11

### Fixed

- **iOS: a fresh install hung after the user granted location.** Core Location
  answers a delegate on the run loop of the thread that created the manager, and
  `requestPermissions` built its `CLLocationManager` on Capacitor's plugin queue,
  whose threads never run theirs. The prompt showed, the user tapped Allow, and
  the authorization callback had nowhere to land, so the call never resolved. It
  only bites when the status is still `notDetermined`, which is why reopening the
  app got past it. The one-shot fix behind `getCurrentLocation` had the same
  shape — `start()` had been moved to main, the construction had not — so it
  could only end by its timeout. Every manager with a delegate is now built through
  `LocationManagerFactory.make()`, on main; the shared `BGLocationManager` is
  built in `load()` so a `static let` never initializes off main.

  Verified on an iPhone 18 Pro simulator (iOS 27.2): the five new
  `LocationManagerThreadTests` build each manager from a background queue and
  assert the thread; without the fix four fail and the factory's own test stays
  green by design, and a source guard lists every direct `CLLocationManager()`
  that is not a read-only status check.

## [4.1.1] - 2026-09-02

### Fixed

- **iOS: a deleted shift was retried forever too.** #63 shipped in 4.1.0 on
  Android only; the iOS sync path had the same defect, because nothing there
  treated 404 differently from any other failure and no retry ceiling existed.
  `PostLocationTask` had arms for 285 and 401 and dropped everything else into
  one bucket, and `BackgroundSync` restored the rows to pending on any non-2xx,
  so they were re-sent forever. The same rule now applies on both platforms —
  only 404, and only sustained for a minute, with a 2xx clearing the run and
  5xx / no-network / 401 neither counting as evidence nor destroying it. The
  Swift detector is a deliberate transcription of the Kotlin one rather than a
  fresh design: the rule is a contract between the platforms, and two
  implementations that drift on what "the shift is gone" means would be worse
  than one platform not having it. On retirement `BGFacade` stops tracking.
  ([#67])

  Verified on an iPhone 17 Pro simulator (Xcode 26.6, arm64): 74 tests, 0
  failures, including a wiring test that drives the real `PostLocationTask.add()`
  path against a stubbed 404 transport. Disabling the wiring fails 3 of its 4
  cases and leaves the two that assert non-firing green.

  Not at parity yet, and deliberately out of scope here: Android persists a
  `shift_gone` reason so the next app open can explain the silence, and iOS has
  no kill-reason store at all — nothing there emits `serviceRestarted`. iOS
  reuses the existing abort event, so tracking stops but the cause is not
  reported. `ServiceRestartReason`'s `shiftGone` stays documented as Android
  only until that lands.

## [4.1.0] - 2026-09-02

### Added

- **`permissionLost`, a new `serviceRestarted` reason.** A shift that stops
  because the permission went away used to be indistinguishable from a shift
  that stopped because the driver drove into a tunnel: both are silence. The
  reason is persisted at the moment the service stands down, so whoever opens
  the app next can say what actually happened. ([#59])

- **`shiftGone`, a new `serviceRestarted` reason.** Terminal by design, unlike
  every other reason in the union: nothing brings the service back on its own,
  because there is nothing left to track for. It is what lets the next app open
  say "that shift was deleted" instead of showing a driver a shift the server
  has forgotten. ([#63])

### Fixed

- **A revoked location permission crash-looped the app on Android 14+.** The
  platform kills the process on a runtime revoke — its own standard behaviour —
  `START_STICKY` brings the service back, and the restart called
  `startForeground` on a service declared `foregroundServiceType="location"`
  without the permission that type requires. The `SecurityException` escapes
  `onStartCommand`, so the platform turns it into a force-close dialog; it fired
  twice per revoke, and again whenever the app was reopened after Android
  auto-revoked the permission for being unused, which meant the app died before
  any JavaScript could run and could not report why it had gone quiet. A shared
  gate now answers "may a `location`-typed foreground service start at all" for
  **both** doors into `startForeground` — the service and the out-of-process
  reviver — because guarding only the service leaves the reviver asking every
  fifteen minutes, and that is what turns a single crash into a loop. The check
  runs *before* the service records that it should be running, which is the half
  that matters: four lines later would stop the crash and keep the loop.
  `onStartCommand` returns `START_NOT_STICKY` while the gate is closed so the
  platform stops re-delivering, and `shouldBeRunning` is deliberately left
  standing — the shift is still supposed to be running, it just cannot be, so
  re-granting the permission resumes it with no extra bookkeeping. Coarse
  location counts: the platform accepts either for the foreground-service type,
  and refusing on coarse alone would switch off a shift the system was willing
  to run. ([#59])

- **The #59 guard traded one crash for another.** Placing it inside
  `LocationService.start()` was too late: `startForegroundService` is a promise
  that the service will call `startForeground` within a few seconds, and the
  guard returned without calling it, so the platform killed the app with
  `ForegroundServiceDidNotStartInTimeException` — traced on an Android 14
  emulator 15 ms after the refusal. A service that has already been started has
  no legal move here, because going foreground with `foregroundServiceType=
  "location"` and no permission throws `SecurityException` all over again. The
  only fix is not making the promise, so the guard now runs in the **callers**,
  before `startForegroundService`. There are three, and #59 had guarded one:
  `BGFacade.start()` — the path the host app takes when it reopens after Android
  auto-revoked the permission for an unused app — `BootReceiver`, where a reboot
  meets a permission revoked while the device was off, and `ServiceReviver`,
  which already had it. The guard inside the service stays as a net for anything
  that reaches it another way. `BGFacade.start()` now reports whether it started
  anything, so a refusal reaches JavaScript as a rejection instead of resolving
  as though tracking had begun. ([#59])

- **The `raw` provider stopped delivering when the app's task was removed.** Not
  a crash and not a kill: the process stayed alive, the service stayed listed,
  the foreground notification kept saying the shift was on, and nothing was
  measured. Swiping the app out of recents produced 0 positions in 120 s where
  backgrounding it produced 9 in 90 s, with one
  `RejectedExecutionException: Handler ... is shutting down` per interval and no
  plugin log lines at all. `requestLocationUpdates`'s four-argument overload
  binds delivery to the **calling thread's** Looper, and `onConfigure()`
  re-subscribes — so the live subscription was the one made by the last
  `configure()`, which host apps call from JavaScript, which Capacitor runs off
  the main thread. The subscription lived exactly as long as whoever happened to
  create it. That is also why a tablet could post for 38 days with the app closed
  while an emulator went silent at once: `onStartCommand` paths (boot receiver,
  `startOnBoot`, sticky restart) bound to the main Looper and survived — two
  start paths with different lifetimes, not two states of one. The subscription
  is now bound to a Looper the **service** owns, which is also what both GMS
  providers already did, so all three finally behave the same way instead of one
  inheriting the lifetime of an accident. ([#60])

- **A deleted shift was retried forever with the app closed.** The device kept
  taking fixes and POSTing them, the server answered 404 to every one, and
  nothing stopped: no retry ceiling existed anywhere in the plugin — no
  `runAttemptCount`, no `Result.failure()`, no `maxAttempts` — and both senders
  answered *any* non-2xx with `Result.retry()`. A tablet with the app closed
  spent 38 days posting for a shift deleted on 6-jul-2026, at 276 POSTs per 90
  seconds; that is a personal phone tracking somebody who believes it is
  switched off, and `startOnBoot: true` means a reboot did not cure it. The
  server-driven stop signal that already existed was no help: HTTP 285 only
  fires an event, and events reach a listener that does not exist once the
  WebView is gone, so every stop signal was advisory and evaporated in exactly
  the situation that needed it. A sustained minute of 404 — and only 404, the
  one code where the server answered that this shift does not exist — now
  retires tracking, stands the reviver down and retires the notification. The
  rule is deliberately narrow: 5xx is a backend having a bad time, `-1` is a
  tunnel, 401 is a token to refresh, and none of them says the shift is gone, so
  none of them can stop a shift. Failures that say nothing neither count as
  evidence nor destroy it, so a driver moving in and out of coverage still
  accumulates the minute. This is the one stop that clears `shouldBeRunning`
  rather than leaving it armed — the opposite of the permission stand-down
  above, and for the opposite reason. ([#63])

## [4.0.0] - 2026-08-04

### BREAKING

Four of the corrections below change what a consumer observes, so this is a
**major release**, not a patch. They are listed here rather than buried in
"Fixed" because each one is a value someone may already be matching on.

- **`LogEntry.level` now comes back lowercase** (`'error'`, not `'ERROR'`),
  matching the `LogLevel` union it was always typed as. Anyone who worked around
  the bug by comparing against `'ERROR'` breaks; anyone who trusted the type
  starts working.
- **`phoneUsageWhileDriving` nests its location** under `location`, like every
  other driving event and like its published type. Consumers reading the fix
  fields at the top level break.
- **`capabilities.activityRecognition` reports `false` on Android**, where the
  `activity` event has no producer. `bg.require('activityRecognition')` now
  throws there instead of resolving.
- **`StationaryLocation.radius` is optional.** It is source-breaking for
  TypeScript consumers assigning it to a `number`; iOS never delivered one.

### Fixed

- **Nothing outside the process could revive a killed service.** Every recovery
  path belonged to the service itself, which is a contradiction: START_STICKY
  covers a memory kill and nothing else, the BootReceiver covers a reboot and
  only with `startOnBoot`, `onTaskRemoved` covers nothing, and the in-service
  watchdog cannot fire once the service is gone. That is the shape of the
  611-minute blackout — it died and stayed dead until a human opened the app the
  next morning, with `stopOnTerminate: false` and `startOnBoot: true` both set,
  because both are instructions to a process that no longer exists. A
  `PeriodicWorkRequest` outside the service now checks every fifteen minutes and
  restarts it. Arming it can never throw: a safety net that prevents tracking
  from starting turns a recoverable outage into a guaranteed one. ([#54])

- **`startOnBoot` was standing in for a fact nobody recorded.** It answers
  "should a reboot start tracking", not "was tracking running", and the
  substitution failed both ways: a reboot after the driver stopped used to report
  the location of someone off duty, and an active shift with `startOnBoot: false`
  was silently lost. The service now records whether tracking is supposed to be
  running, which is also what keeps the reviver from resurrecting a shift that
  was ended on purpose. ([#54])

- **Four defects in the watchdog.** It could not be enabled at runtime —
  `scheduleWatchdog` was reachable only from `start()`, so `configure({
  enableWatchdog: true })` was accepted, persisted, returned by `getConfig()` and
  scheduled nothing — nor disabled, since the tick never re-read the flag. It was
  blind in the worst case: the guard required a previous fix, and the buffer is
  cleared on every service lifecycle, so a service that came back and never
  received one never fired. And when it did fire it did not move the mark it
  measures against, so it restarted the provider every interval indefinitely,
  writing a kill reason and firing an event each round — the watchdog becoming
  the outage it watched for. ([#54])

- **Two paths that could kill the host process.** `LocationDAO` ran `VACUUM`
  inside an open transaction — SQLite rejects that, `execSQL` throws, and nothing
  catches it on the way up through the location callback, which runs on the main
  looper. Reachable whenever `maxLocations` decreases. And `configure()` shut the
  POST executor down before replacing it while `handleLocation()` read the same
  reference unsynchronised from the main looper, so a fix landing in that window
  hit `submit` on a terminated executor. Both are now ordered so the worst case
  is harmless. ([#54])

- **The offline queue enqueued one sync worker per fix.** `triggerSync` used
  `WorkManager.enqueue` with no uniqueness and no network constraint, while
  `PostLocationTask` crosses the sync threshold on every failed and every offline
  POST — so with the backend down for forty minutes a driver reporting every
  fifteen seconds enqueued ~160 workers, each of which read the same pending rows
  into memory and POSTed the whole batch. It is `enqueueUniqueWork` with `KEEP`
  and `NetworkType.CONNECTED` now. ([#54])

- **`persistKillReason` recorded restarts, not deaths.** The timestamp was taken
  at the moment of the restart rather than of the death — for a 611-minute gap
  the two differ by 611 minutes and the wrong one was reported — and a service
  that died and never returned wrote nothing at all, because every call site is
  on the way back up. The service now stamps a last-alive time while running, so
  a death with no exit path can still be dated; `appRemoved` is persisted as well
  as fired, since firing it reaches a WebView that has just been destroyed with
  the task and it was therefore one of four published reasons the query could
  never return; and a clean start clears the previous reason, which nothing ever
  did — a `boot` from three weeks ago used to be reported on every shift. ([#54])

- **The same restart reason came out spelled two different ways.** The
  `serviceRestarted` event mapped the persisted constants to the documented
  camelCase union inline in the bridge, while `diagnostics.killReason()`
  resolved the raw SharedPreferences string — so the same kill was reported as
  `systemKill` through one door and `system_kill` through the other. Consumers
  that validate against `ServiceRestartedPayload['reason']` dropped the
  `killReason()` answer, and because the call still resolved successfully, they
  dropped it silently.

  What made it survive review is which values broke: `watchdog` and `boot` are
  spelled identically internally and publicly, so three of the four looked
  correct and the only one that fell through was `systemKill` — the reason
  anyone calls this API for in the first place. `killReason()` is also the only
  door for a service that died and never came back, since nothing is alive then
  to emit an event, so this took out the case the API exists to cover.

  The mapping now lives in one place, `ServiceEvent.publicReason()`, used by
  both exits. The persisted constants are unchanged on purpose: they are written
  to SharedPreferences and survive app upgrades, so renaming them would be a
  data migration wearing a rename's clothes. `ServiceRestartReason` is exported
  and `killReason()` is typed with it, so a future divergence is a compile
  error rather than a silent drop. ([#56])

- **A silent, permanent blackout in `RawLocationProvider`.** `pickProviders()`
  filtered by `isProviderEnabled` and was evaluated ONCE, in `onStart()`, while
  `onProviderEnabled` only wrote a log line. Anything switched off at that moment
  — a shift opened with GPS disabled, a few seconds of airplane mode, the OS
  dropping a provider — was never subscribed and nothing ever tried again; with
  everything off, `activeProviders` came back empty and no listener existed at
  all, so the callback that could have recovered it was never registered. From
  the outside: a tracker that reports nothing and recovers only when the service
  itself restarts, which for a background app means when a human opens it hours
  later. It now subscribes to the providers the config WANTS and the device HAS,
  regardless of their current state — a disabled-but-present provider is a legal
  subscription that delivers nothing until it comes up — and `onProviderEnabled`
  registers the one that was missing.

  The provider keeps TWO facts apart now: what it is registered for, and whether
  any of that can currently deliver. Collapsing them into one flag — which the
  first two attempts at this fix did — broke `onStop()` (it stopped
  unregistering, leaving the system listener attached for the life of the
  process), `onConfigure()` (it stopped applying), and made the "can deliver"
  flag unable to climb back to true after a shift opened with location switched
  off. `RawLocationProviderTest` now covers the state machine; it had none, which
  is why the original defect shipped and why both repair attempts shipped a
  regression past a green suite.

- **`notificationChannel` was read by the config mapper and written by neither
  serializer** — the same `toJSObject`/`toJSONObject` pair that dropped the body
  template in #50, in the same file. The channel applied on the first
  `configure()` and was lost on every reload from disk (service restart, boot),
  silently moving the foreground notification to the fallback channel, and
  `getConfig()` could not reveal the drift because it reads through that same
  serializer.

- **`getLogEntries()` returned log levels in UPPERCASE** against the lowercase
  `LogLevel` union. The write path normalised, so filtering by `minLevel` worked
  and nothing looked broken — but `entries.filter(e => e.level === 'error')`
  matched nothing, ever, on both platforms. The existing test locked the two
  natives to each other and never to the type they both feed.

- **`queryParams` with any numeric value was dropped entirely on iOS.** A
  heterogeneous `as? [String: String]` cast is all-or-nothing, so one number lost
  every key — leaving every `{placeholder}` in the URL and body template
  unresolved — while Android coerced with `toString()`.

- **`getConfig()` echoed `iosBackgroundFallback` in the internal lowercase**
  (`regionmonitoring`) while the `iosFallbackActivated` event normalised to the
  published spelling. Same asymmetry as the restart reason: one exit translates,
  the other hands back storage.

- **`stationaryExitMode` travelled as the public `'poll'`** where the native
  constant is `'polling'`, working only because it fell into an else branch. The
  mapper now translates, and the wire type is a union instead of a bare `string`.

- **`stationary` dropped `radius` on Android**, which `getStationaryLocation()`
  did deliver — so whoever tested through the getter saw it work. iOS still
  cannot provide it at all: its `onStationaryChanged` delegate never receives a
  radius, so neither its event nor its getter can carry one. Rather than leave a
  required field unfulfilled on a whole platform, `StationaryLocation.radius` is
  now **optional** and says so; closing it on iOS means changing the provider
  delegate and is separate work.

- **`phoneUsageWhileDriving` emitted the location flat** on both platforms while
  the type nests it under `location`, the lone outlier among the driving events.
  The two natives agreeing with each other is why cross-platform testing could
  not surface it.

- **`sos` carried no position in the JS event on Android.** The only caller
  hard-coded `locationId` to null and no location travelled to listeners — the
  priority-sync POST did carry one, so this was the event, not the alert. The
  user payload is now flattened first with `location` skipped, so a caller
  passing `sos({ location: 'Lobby A' })` cannot overwrite the coordinates, which
  is what iOS already did and web achieves the other way round. `SosPayload`'s index signature meant
  TypeScript accepted `event.location` on every platform without complaint.

### Changed

- **`capabilities.activityRecognition` now reports `false` on Android.** The
  `activity` event has no producer there: the provider consumes `DetectedActivity`
  internally for the stationary machine, but nothing constructs
  `ServiceEvent.Activity`. Advertising the capability made an app prompt the user
  for `ACTIVITY_RECOGNITION` and then wait forever for an event that cannot
  arrive. Wiring the event is a separate change; this makes the contract honest
  in the meantime.

## [3.0.1] - 2026-08-03

### Fixed

- **The body template survived only in memory: every config read from disk lost
  it.** Of the two config serializers, `toJSObject` (config → JavaScript) wrote
  the template and `toJSONObject` (config → SQLite, the one `ConfigDAO`
  persists) did not. Any consumer that re-read the config from storage got
  `template = null`, fell through to `LocationTemplateFactory.empty()` in
  `PostLocationTask`/`BackgroundSync`, and POSTed the flat default payload
  instead of the configured shape — silently, since the plugin cannot tell that
  the server rejected it. It hit the three storage readers: service
  start/reconfigure, every sync flush, and boot. Both serializers now share a
  single `templateToJSON` helper so they cannot drift apart again. ([#50])

[#50]: https://github.com/gachlab/capacitor-background-geolocation/issues/50
[#67]: https://github.com/gachlab/capacitor-background-geolocation/issues/67
[5.0.0]: https://github.com/gachlab/capacitor-background-geolocation/releases/tag/v5.0.0
[4.1.2]: https://github.com/gachlab/capacitor-background-geolocation/releases/tag/v4.1.2
[4.1.1]: https://github.com/gachlab/capacitor-background-geolocation/releases/tag/v4.1.1
[4.1.0]: https://github.com/gachlab/capacitor-background-geolocation/releases/tag/v4.1.0
[4.0.0]: https://github.com/gachlab/capacitor-background-geolocation/releases/tag/v4.0.0
[#54]: https://github.com/gachlab/capacitor-background-geolocation/issues/54
[#56]: https://github.com/gachlab/capacitor-background-geolocation/issues/56
[#59]: https://github.com/gachlab/capacitor-background-geolocation/issues/59
[#60]: https://github.com/gachlab/capacitor-background-geolocation/issues/60
[#63]: https://github.com/gachlab/capacitor-background-geolocation/issues/63

## [3.0.0] - 2026-07-06

### v3 API redesign (BREAKING)

The rule: **modernize the structure, not the syntax.** The Capacitor bridge stays
`Promise` + `addListener`; the win is a composed facade over a flat native contract.
The only consumer is `drivers-web`, so the break is intentional. See the blueprint
for the full rationale.

#### Changed (BREAKING)

- **`BackgroundGeolocation` is now a FACTORY**, not a pre-built instance: `const bg =
BackgroundGeolocation()` (zero-config → shared singleton) or `BackgroundGeolocation({ native })`
  to inject a bridge (testing). The whole SDK is functional with constructor-function DI — each
  sub-API is a `Name(deps)` factory closing over its state; dependencies are injected, not `new`ed.
- **Flat plugin surface → composed facade.** `import { BackgroundGeolocation }` is now
  an instance of composed sub-APIs: `bg.tracking` · `bg.locations` · `bg.geofences` ·
  `bg.sync` · `bg.driver` · `bg.logs` · `bg.permissions` · `bg.diagnostics` ·
  `bg.recordings` · `bg.platform`, plus top-level `bg.on()`, `bg.sos()`,
  `bg.capabilities()`, `bg.supports()`. The raw flat proxy is still available as
  `NativeBackgroundGeolocation` (escape hatch).
- **Composed, two-tier config** replaces the ~70 flat fields. `bg.configure(base)` sets
  the shared tier once (`location`/`transport`/`notification`/`survival`/…); features
  override only their delta via a `base ⊕ session ⊕ per-call` cascade (deep-merge maps,
  replace scalars, `null` = unset). No more `[extra: string]` index signature — a typed
  `native` escape hatch remains for raw wire flags.
- **Clean output shapes**: string error codes (`'unavailable'`), `AuthorizationStatus`
  strings, lowercase geofence `action` (`enter`/`exit`/`dwell`), `Geofence.loiteringDelayMs`.
- **Cordova-compat layer retired** (the old ~1600-line `definitions.ts`).

#### Added

- **Capability gating** — `bg.capabilities()` (memoized, rejections not cached) +
  `bg.supports(cap)`; gated APIs (`bg.driver.*`, `bg.diagnostics.oem.*`) throw a typed
  `CapabilityError` off-platform instead of returning silent no-ops.
- **`bg.locations.current({ signal })`** — `AbortSignal` on the one-shot (cancels the
  caller's wait; native GPS keeps its own lifecycle) + `cancelCurrentLocation()`.
- **`bg.logs.stream()`** — async-generator that hides `fromId` paging; breaking early
  stops fetching.
- **Disposable handles** — `using sub = bg.locations.on(cb)` and
  `await using s = await bg.tracking.start()` auto-clean at scope end (`Symbol.dispose`
  / `Symbol.asyncDispose`, polyfilled). Additive: `.remove()` / `.stop()` still work.
- **`transport.mode`** → wire `httpMode` (live-POST batch/single), previously reachable
  only via the escape hatch.

#### Internal

- Native contract segregated into role interfaces (`definitions/roles.ts`), composed by
  intersection; flat wire config in `definitions/wire.ts`.
- `toFlatConfig` **coverage guard test** — fails if a `NativeConfig` wire key has no
  mapping (compile-time exhaustive table + runtime maximal-config check).
- TypeScript target bumped es2017 → **es2022** (+ `esnext.disposable` lib) for async
  generators and `using`.

#### Finalization (altitude + correctness)

- **Single sticky-replay primitive** (`stream.ts`): one `stickyReplay()` now owns the
  ordering guard reimplemented three times before (native stream, `config.on`,
  `bg.on('authorization')`). Fixes the `config.on()` double-delivery race and the
  authorization sticky delivering `{ status: undefined }`. `makeAliasedOn()` dedups the
  sub-API `.on()` bodies; `bg.config` is exported as its authored interface.
- **`configChanged` native event** — the persisted base config is now a native
  source-of-truth: a write from another facade instance (or the raw proxy) notifies every
  `bg.config` subscriber (self-echo deduped).
- **`SyncConfig.method`** — sync HTTP method is independent of `transport.method` (falls
  back to it), no longer hard-tied.
- **web**: `locations.pending({ consume: true })` no longer deletes already-synced fixes —
  only the un-synced (valid) locations are consumed.
- **Android**: `getConfig()` caches in-memory (parity with iOS); `getCurrentLocation`
  honors `maximumAge`; `PluginCall` Long options (`timeout`, `maximumAge`, `locationId`)
  are parsed robustly (Capacitor's `getLong` silently dropped bridged JS numbers, so
  `timeout` was never honored and `deleteLocation` always rejected).
- **Android**: `bg.locations.all()` no longer returns soft-deleted rows — a `delete(id)`'d
  (or synced-out) location is excluded, matching iOS (`status != 0`) and web (hard delete).
- **Native one-shot hardening**: Android fused fix resolves the waiter exactly once
  (atomic with cancel/drain); iOS one-shot starts off the blocking thread and its
  semaphore signals at most once.

## [2.0.0] - 2026-06-25

Legacy cleanup of the Cordova-era inheritance. The only consumer is `drivers-web`,
so these breaking changes are intentional.

### Removed (BREAKING)

- **Cordova-era plugin methods** `isLocationEnabled`, `watchLocationMode`,
  `stopWatchingLocationMode` (iOS + Android) — not part of the TypeScript contract;
  the latter two were no-ops.
- **Android**: the `LocationManager` fallback inside `DistanceFilterLocationProvider`.
  This provider is now **Play Services (fused) only** — devices without Google Play
  Services are no longer supported by it (use the `raw` provider for those).
- **Android**: the legacy per-column config storage in the `configuration` table and
  its fallback hydration — config is now a single `config_json` blob.

### Changed (BREAKING)

- **Android**: the on-disk database was renamed `cordova_bg_geolocation.db` →
  `gachlab_bg_geolocation.db` and reset to v1. The ~190 lines of Cordova migration
  history were dropped. **Locations/config persisted by a previous version are not
  carried over** on upgrade (the unsynced queue starts empty).

### Internal

- Removed dead `JosueLMM`/`MAURLocation` references; copyright is uniformly `gachlab`.

## [1.7.0] - 2026-06-24

### Fixed

- **Android** (geofencing, critical): `GeofenceManager` built its transition
  `PendingIntent` with `FLAG_IMMUTABLE`, which GMS `GeofencingClient.addGeofences`
  rejects with "PendingIntent must be mutable" (opStatusCode 10) on **API 31+**. This
  silently broke **all** geofence transitions on Android 12+ (no ENTER/EXIT/DWELL ever
  fired). Now uses `FLAG_MUTABLE` on API ≥ 31.

### Added

- **`geofenceError` event** (all platforms): a geofence that fails to register or
  monitor now surfaces a dedicated `geofenceError` (`{ id?, message }`) instead of
  failing silently — iOS (region cap / monitoring failure), Android (GMS registration
  failure or invalid geofence), web (invalid geofence).
- **Phone-usage detection by sensor on Android**: mirror of the iOS
  `SensorFusionDetector` phone-usage path (accel/gyro jitter), gated by `sensorFusion`
  so it does not double-count with the GPS bearing-jitter path.
- **Sensor phone-usage feeds the trip score** on both native platforms.
- **Web geofencing**: real JS geofence engine over `navigator.geolocation`
  (initial ENTER when already inside, EXIT, DWELL, `geofenceError`) — previously a no-op.

### Changed

- **iOS**: `SensorFusionDetector` phone-usage is now gated by `sensorFusion`, fixing a
  double-count with the GPS phone-usage path when `sensorFusion` was off.
- **Tooling**: migrated to the native **TypeScript 7** compiler. Type-aware ESLint
  (`@typescript-eslint`) is temporarily paused (incompatible with the native compiler);
  `lint` runs Prettier and `typecheck` (`tsc --noEmit`) is the type gate.

### Tests

- Geofencing E2E across all three platforms: iOS (simulator), Android (GMS emulator),
  and web (Playwright + Chromium with mocked geolocation).

## [1.6.7] - 2026-06-18

### Fixed

- **iOS** (`BackgroundSync`): guard `syncUrl` / documents-directory resolution to
  avoid a force-unwrap crash when sync is not yet configured (#42).

## [1.6.6] - 2026-06-18

### Fixed

- **Android**: resolve `@`-placeholders inside nested objects and arrays in the
  location POST template, not just top-level keys (#40).

## [1.6.5] - 2026-06-18

### Fixed

- **Android**: set request headers _before_ `requestMethod`/`doOutput` on the
  `HttpURLConnection`. Real fix for the intermittent HTTP `-1` responses (#38).

## [1.6.4] - 2026-06-18

### Fixed

- **Android**: set request headers before `setFixedLengthStreamingMode` as a
  first attempt at the HTTP `-1` failures (superseded by 1.6.5) (#37).

## [1.6.3] - 2026-06-18

### Fixed

- **Android**: escape `}` in the `UrlTemplateResolver` regex — strict ART
  runtimes threw on class init otherwise (#35).

## [1.6.2] - 2026-05-30

### Fixed

- **Android**: replace `ThreadLocal.withInitial` with a subclass override for
  API 23+ compatibility (#33).

## [1.6.1] - 2026-05-29

### Fixed

- **Android build**: declare Kotlin via buildscript classpath instead of
  `apply plugin: 'kotlin-android'` — AGP 9.x integrates Kotlin and applying it
  explicitly threw "extension 'kotlin' already registered" (#31, #32).

## [1.6.0] - 2026-05-27

### Added

- **`crashConfirmWindowMs`** (Android + iOS): deferred `possibleCrash` confirmation window.
  When > 0, the crash event is held until the vehicle stays stopped for the configured ms
  after the velocity drop; if speed recovers before the window elapses the event is
  cancelled. Default `0` preserves existing fire-immediately behaviour.
- **`phoneUsageWhileDriving` GPS heuristic** (Android + iOS): bearing-jitter detection for
  the case where `sensorFusion: false`. Fires `phoneUsageWhileDriving` when ≥ 3 bearing
  oscillations (5–25° deltas at 5–80 km/h) occur within `phoneUsageWindowMs`.
  New config fields: `sensorFusion`, `phoneUsageWindowMs`, `phoneUsageCooldownMs`.
- **E2E driving-events test** (`.github/scripts/e2e-driving-events.sh`): three scenarios —
  crash detection, phone-usage jitter, and crash-confirm cancellation on speed recovery —
  wired into CI as the `android-e2e-driving` job.
- **Web implementation** (`src/web.ts`): location store (SQLite-like in-memory), session
  support, and sync queue. Methods that require native GPS resolve with empty/stub results
  on web as documented.

### Removed

- `registerHeadlessTask` removed from the iOS bridge. The method was a no-op on iOS since
  headless tasks are an Android-only concept; keeping it caused confusion and stale test
  coverage. Android support is unchanged.

## [1.5.0] - 2026-05-27

### Added

- **Priority sync** for safety-critical events. Configured events (`possibleCrash` and `sos`
  by default) are POSTed immediately via a dedicated channel that bypasses the regular sync
  queue. The channel deduplicates by event timestamp, retries with configurable backoff, and
  queues events in memory when offline (flushed as soon as connectivity is restored).
  - New config fields: `prioritySyncEvents`, `prioritySyncUrl`, `prioritySyncRetries`,
    `prioritySyncRetryDelays`.
  - New events: `prioritySyncSuccess` (`{ eventType, attemptNumber }`),
    `prioritySyncFailed` (`{ eventType, httpStatus, attempts }`).
  - Android: `PrioritySyncManager` using `NetworkCallback` for connectivity detection.
  - iOS: `PrioritySyncManager.swift` using `NWPathMonitor` + `URLSession`.

---

## [1.4.0] - 2026-05-27

### Added

- **Idle detection** during active trips. Fires `idleStart` when the vehicle has been
  stationary for ≥ `drivingEvents.idleThresholdMs` (default 5 min); fires `idleEnd` when
  movement resumes. `idleEnd` payload includes `durationMs`.
  New config fields: `drivingEvents.idleThresholdMs`, `drivingEvents.idleEndThresholdMs`.
- **Per-trip driver behavior score** (`getTripScore()` + `tripEnd.score`). Penalty-based score
  0–100 across speeding, hard-braking, rapid-acceleration, sharp-turn, and phone-usage events.
  Category weights are configurable via `drivingEvents.scoring`; weights must sum to 100.
  `tripEnd` now includes `score?: TripScore`. New method: `getTripScore()`.
  - Android: `TripScore.kt` + `ScoreCalculator.kt` (stateless, JVM-testable).
  - iOS: `TripScore.swift` + `ScoreCalculator.swift` equivalents.
  - New unit tests: `ScoreCalculatorTest` (6 cases) + updated `DrivingEventsDetectorTest`.

---

## [1.3.0] - 2026-05-27

### Added

- **Geofencing API**: `addGeofences`, `addGeofence`, `removeGeofence`, `removeGeofences`,
  `removeAllGeofences`, `getGeofences`. Zones persist across service restarts.
  - Android: `GeofencingClient` (Google Play Services); `GeofenceBroadcastReceiver`;
    geofences stored in SQLite and re-registered on startup.
  - iOS: `CLCircularRegion` via `CLLocationManager.startMonitoring(for:)`; dwell detection
    via per-region `Timer`; zones stored in `UserDefaults`. **Limit: 19 user geofences**
    (one slot reserved for the significant-change monitor).
  - New events: `geofenceEnter`, `geofenceExit`, `geofenceDwell` — each carries
    `{ geofenceId, label, location, metadata, dwellMs? }`.
  - New `GeofenceConfig` type: `{ id, latitude, longitude, radius, label?, notifyOnEnter?,
notifyOnExit?, notifyOnDwell?, dwellMilliseconds?, metadata? }`.
- **Trip–geofence integration**: `drivingEvents.tripStartGeofenceIds` / `tripEndGeofenceIds` —
  auto-start or auto-end a trip when the device crosses a nominated geofence boundary.

---

## [1.2.0] - 2026-05-27

### Added

- **WorkManager headless task** (Android): `registerHeadlessTask()` now schedules a
  `PeriodicWorkRequest` via `WorkManager` instead of the previous `JsEvaluator` WebView.
  This survives Android 12+ background-activity restrictions that would prevent launching
  a WebView from a killed process. New config field: `headlessTaskTimeoutMs`.
- **iOS background fallback config**: `iosBackgroundFallback: 'significantChanges' |
'regionMonitoring' | 'none'` lets apps pick the strategy used when iOS suspends regular
  location updates. New event: `iosFallbackActivated → { reason: string }`.
- **`getBackgroundKillReason()`** available on both platforms. Android returns the last
  watchdog / OOM / system-kill cause persisted in SQLite; iOS returns `{ reason: null,
timestamp: null }` (iOS does not expose a kill reason).

---

## [1.1.0] - 2026-05-27

### Added

- **Android core rewritten in Kotlin** under `com.gachlab.*`. No Java remains in the main
  source tree. Eliminated runtime dependencies: `gson`, `slf4j`, `logback-android`,
  `jparkie-promise`, `android-permissions`. SyncAdapter / AuthenticatorService /
  ContentProvider replaced by WorkManager + `LocationDAO` / `SessionDAO` / `ConfigDAO`.
- **iOS core rewritten in Swift**. All `MAURBackgroundSync`, `BGFacade`, and provider
  classes ported to Swift 5. No Objective-C in `Sources/`.
- **`DrivingEventsDetector`** — pure Kotlin state machine, zero Android imports, fully
  testable on the JVM without an emulator. Covers trip lifecycle, speeding, hard-brake,
  rapid-acceleration, sharp-turn, and crash detection.
- **`OemHelper`** — auto-start / background-activity intents for Xiaomi, Huawei, Oppo,
  Vivo, Samsung, OnePlus, and Asus.
- **`serviceRestarted`** event: fires when the Android foreground service is restarted by
  the watchdog, an OS kill, or the boot receiver.
  Payload: `{ reason: 'watchdog' | 'system_kill' | 'boot' }`.
- **Kill diagnostics**: `getBackgroundKillReason()` on Android persists the most recent
  watchdog / OOM / system-kill cause in SQLite for post-mortem debugging.
- **E2E test infrastructure**: `e2e-background-survival.sh` + `android-e2e` CI job.
  Installs the example-app APK, grants permissions, injects GPS fixes via `adb emu geo fix`,
  and asserts ≥ 5 locations stored in the plugin's SQLite DB.
- **Unit tests**: `DrivingEventsDetectorTest` (JUnit 5), `ConfigMapperTest` (Android);
  `DrivingEventsDetectorTests`, `BackgroundGeolocationPluginTests` (iOS XCTest).

### Removed

- All Objective-C source files from iOS (`MAUR*` prefix classes superseded by Swift).
- `com.marianhello.*`, `com.evgenii.*`, `ru.andremoniy.*`, `org.apache.*`, `org.chromium.*`
  Java packages from Android.

---

## [1.0.2] - 2026-05-25

### Fixed

- **iOS background sync: HTTP 400 "Invalid request payload JSON format".** `MAURBackgroundSync`
  was collecting all pending locations, serialising them into a JSON **array**, and uploading
  the entire array in a single `NSURLSessionUploadTask`. Strict REST backends (Fastify/Hapi
  with schema validation) expect a single JSON **object** per request — matching what the
  single-POST path (`MAURPostLocationTask`) sends. Fix rewrites `sync:withTemplate:` to
  iterate locations and create one `uploadTaskWithRequest:fromFile:` per location so every
  request body is a single serialised location object. Progress/success/failure delegate
  callbacks and file cleanup remain per-task.

## [1.0.1] - 2026-05-25

### Fixed

- **iOS background sync: HTTP 415 on every location POST.** `MAURBackgroundSync`
  was calling `addValue:forHTTPHeaderField:` for all `httpHeaders` entries
  including `Content-Type`, appending a second `application/json` value to the
  header already set by the hardcoded `setValue:` above it. The resulting
  `Content-Type: application/json, application/json` was rejected by strict
  servers with HTTP 415 Unsupported Media Type. Fix mirrors the existing guard
  in `MAURPostLocationTask` (skip `Content-Type` in the `addValue:` loop).

## [1.0.0] - 2026-05-13

Pulled in v4.5.4 native bug-fixes from upstream cordova plugin.

### Fixed

- **HTTP POST: skip null / `JSONObject.NULL` / `NSNull` values when
  serialising form-urlencoded bodies.** Previously these were sent as the
  literal string `"null"` (or `"<null>"` on iOS), which Traccar's
  `OsmAndProtocolDecoder` rejects with HTTP 400 / `NumberFormatException`
  on inputs like `speed=null`. Placeholders that resolve to no value
  (`@speed`, `@events`, `@battery`, …) are now omitted from the body.
  Affects both platforms.
  - Android: `com.marianhello.bgloc.HttpPostService.toQueryString`
  - iOS: `MAURPostLocationTask` form-encoder branch

## [1.0.0] - 2026-05-12

First public release.

### Added

- **40 plugin methods** mirroring the Cordova spec. New entries since 0.1.0:
  `switchMode`, `getLocations`, `getValidLocationsAndDelete`, `clearSync`,
  `getPendingSyncCount`, `startSession`, `getSessionLocations`, `clearSession`,
  `getSessionLocationsCount`, `getDiagnostics`,
  `isIgnoringBatteryOptimizations`, `requestIgnoreBatteryOptimizations`,
  `openBatterySettings`, `openAutoStartSettings`, `getManufacturerHelp`,
  `getPluginVersion`, `requestBackgroundLocationPermission`,
  `requestActivityRecognitionPermission`, `requestNotificationPermission`,
  `openSettings`, `triggerSOS`.
- **28 event-listener overloads** covering the v3.5/v4.x driver-insight surface:
  `heartbeat`, `syncStart`, `syncProgress`, `syncSuccess`, `syncError`,
  `tripStart`, `tripEnd`, `moving`, `stopped`, `speeding`, `providerChange`,
  `sos`, `hardBrake`, `rapidAcceleration`, `sharpTurn`, `possibleCrash`,
  `phoneUsageWhileDriving` in addition to the existing 11 lifecycle events.
- Full `ConfigureOptions` interface (60+ fields) including sync transport
  (`headers`, `httpMethod`, `httpMode`, `bodyTemplate`, …), heartbeat,
  mock-location policy, battery stamping, WakeLock policy, stationary tuning,
  accuracy filtering, and the `drivingEvents` configuration block.
- New TS types: `ConfigureOptions` (with `LocationOptions` alias),
  `StationaryLocation`, `LocationError`, `BackgroundGeolocationError`,
  `Activity`, `ServiceStatus` (with `Status` alias), `Diagnostics`,
  `HeadlessTaskEvent`, `PermissionRequestResult`, `ActivityType`,
  `LocationErrorCode`, `HeadlessTaskEventName`.
- `@awesome-cordova-plugins`-style compatibility enums and aliases:
  `BackgroundGeolocationEvents`, `BackgroundGeolocationLocationCode`,
  `BackgroundGeolocationNativeProvider`,
  `BackgroundGeolocationLocationProvider`,
  `BackgroundGeolocationAuthorizationStatus`,
  `BackgroundGeolocationLogLevel`, `BackgroundGeolocationProvider`,
  `BackgroundGeolocationAccuracy`, `BackgroundGeolocationMode`,
  `BackgroundGeolocationIOSActivity`, plus `BackgroundGeolocationConfig`,
  `BackgroundGeolocationResponse`,
  `BackgroundGeolocationCurrentPositionConfig`,
  `BackgroundGeolocationLogEntry`.
- Web fallback implementations for diagnostics, OEM helpers, sync/session
  count queries, notification-permission probing, plugin-version reporting,
  and `triggerSOS` emission.
- Example app coverage for `getDiagnostics`, `getPluginVersion`, `triggerSOS`,
  and additional event subscriptions (`activity`, `authorization`,
  `heartbeat`, `tripStart`, `tripEnd`, `speeding`, `sos`).

### Changed

- Renamed `LocationOptions` → `ConfigureOptions` (with a back-compat alias).
- Renamed `Status` → `ServiceStatus` (with a back-compat alias).
- Tightened `LogEntry` shape to match the Cordova spec (`timestamp`, `level`,
  `message`, `stackTrace`).

- **Android headless task** (`headlessTask(fn)`) — port of the upstream
  Cordova feature. The callback runs in an isolated WebView context when
  the host activity has been killed (`stopOnTerminate: false`). iOS resolves
  the call as a no-op; Web throws `unimplemented`.

### Removed

- Placeholder `watchLocationMode` / `stopWatchingLocationMode` methods (not
  present in the Cordova spec).

## [0.1.0] - 2026-05-12

Initial scaffold and native bridges.

### Added

- Capacitor 8+ plugin scaffold (`@gachlab/capacitor-background-geolocation`).
- TypeScript API mirroring the legacy Cordova plugin surface: `configure`, `start`, `stop`, `getCurrentLocation`,
  `getStationaryLocation`, `getValidLocations`, `getConfig`, `deleteLocation`,
  `deleteAllLocations`, `isLocationEnabled`, `showAppSettings`,
  `showLocationSettings`, `watchLocationMode`, `stopWatchingLocationMode`,
  `getLogEntries`, `checkStatus`, `startTask`, `endTask`, `forceSync`,
  `checkPermissions`, `requestPermissions`.
- Event listeners: `location`, `stationary`, `activity`, `error`,
  `authorization`, `start`, `stop`, `foreground`, `background`,
  `abort_requested`, `http_authorization`.
- Android bridge over the `com.marianhello.bgloc` native core, with full
  permission handling for fine/coarse location, activity recognition, and
  notifications. `ACCESS_BACKGROUND_LOCATION` is intentionally NOT declared
  by the library — consumer apps opt in.
- iOS bridge over the `MAUR*` native core, including a SwiftPM target and a
  CocoaPods podspec with bundled `INTULocationManager`, `FMDB`, and
  `CocoaLumberjack`.
- Web fallback using `navigator.geolocation` (foreground only).
- Example app at `example-app/` exercising the critical methods.
- GitHub Actions workflows: build (web/android/iOS) and release (npm publish
  on `v*` tags).

### Notes

- Not yet published to npm. First public release will be tagged `v1.0.0`.
