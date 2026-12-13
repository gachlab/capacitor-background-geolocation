// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

import Foundation

// MARK: - BGBootstrap

/// Native start-up that does not wait for Capacitor.
///
/// With the Capacitor 9 SwiftUI template the bridge, and so the plugin, only
/// exists once SwiftUI renders `CapacitorView`. When iOS relaunches a terminated
/// app for a location event (a geofence, the stationary area, a significant
/// change) it may connect no scene at all, so nothing would recreate the
/// `CLMonitor`s that event is waiting for or resume a shift that was running.
///
/// `GachlabBGBootstrapLoader` (the ObjC target) calls `start()` on
/// `UIApplication.didFinishLaunchingNotification`, which every launch posts,
/// foreground or background, scene or not. The host app adds nothing. The ObjC
/// side finds this class by its runtime name, so the name is part of the
/// contract and is pinned by a test.
@objc(GachlabBGBootstrap)
public final class BGBootstrap: NSObject {

    private static var started = false

    @objc public static func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !started else { return }
        started = true
        // Same reason as the plugin's `load()`: build the shared managers on main
        // before anything can reach them from another queue. The facade builds
        // `GeofenceManager.shared`, whose `CLMonitor` is what receives the event
        // that launched us.
        _ = BGLocationManager.shared
        BGFacade.shared.resumeIfItWasRunning()
    }
}

// MARK: - TrackingRunState

/// Whether a shift was running when the process last went away: the iOS side
/// of Android's `ServiceReviver.wasSupposedToRun`. `start()` raises it and
/// `stop()` lowers it, so a process the system killed mid-shift still finds it
/// raised at the next launch.
public struct TrackingRunState {
    static let key = "gachlab_tracking_should_run"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var shouldRun: Bool {
        get { defaults.bool(forKey: Self.key) }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}

// MARK: - PendingGeofenceEvents

/// Geofence transitions that happened while no plugin was attached to hear
/// them, kept until the next plugin load hands them to JavaScript.
///
/// Persisted, not in memory: a background relaunch with no scene ends without
/// the bridge ever loading, so the next chance to deliver is the next process.
/// Bounded, oldest dropped first, because a geofence that keeps flapping while
/// the app is never opened must not grow without limit.
public struct PendingGeofenceEvents {
    static let key = "gachlab_pending_geofence_events"
    public static let maxEvents = 50
    private static let lock = NSLock()
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `payload` is what the plugin emits: `id`, `action`, optional `location`.
    public func append(_ payload: [String: Any]) {
        // A location carrying a non-finite number is not JSON. Keep the
        // transition without it rather than lose the transition.
        var payload = payload
        if !JSONSerialization.isValidJSONObject(payload) { payload["location"] = nil }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        Self.lock.lock(); defer { Self.lock.unlock() }
        var stored = defaults.array(forKey: Self.key) as? [Data] ?? []
        stored.append(data)
        if stored.count > Self.maxEvents { stored.removeFirst(stored.count - Self.maxEvents) }
        defaults.set(stored, forKey: Self.key)
    }

    /// Takes every stored event, oldest first, and forgets them.
    public func drain() -> [[String: Any]] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let stored = defaults.array(forKey: Self.key) as? [Data] ?? []
        defaults.removeObject(forKey: Self.key)
        return stored.compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
}

// MARK: - GeofenceEventPayload

/// The one shape of a geofence event for JavaScript, built in one place so the
/// live path and the replay of stored events cannot drift apart.
public enum GeofenceEventPayload {
    public static func make(id: String, action: String, location: BGLocation?) -> [String: Any] {
        var p: [String: Any] = ["id": id, "action": action.lowercased()]
        if let loc = location { p["location"] = loc.toDictionaryWithId() }
        return p
    }

    /// The listener name for a payload's `action`.
    public static func eventName(for action: String) -> String {
        switch action.lowercased() {
        case "enter": return "geofenceEnter"
        case "exit":  return "geofenceExit"
        default:      return "geofenceDwell"
        }
    }
}
