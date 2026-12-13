// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

import Foundation
import CoreLocation

/**
 * Manages user-defined geofences, monitored with `CLMonitor`
 * (`CLMonitorGeofenceBackend`). Legacy `CLLocationManager` region monitoring is not
 * used for geofences. Where the platform cannot monitor circular geofences at all
 * (the iOS 27.2 simulator), that surfaces as a `geofenceError`, not silence.
 *
 * iOS geofence monitoring is app-wide capped at 20 conditions. One slot is reserved
 * for the stationary-detection area (`BGStationaryRegion`, on the provider's own
 * `CLMonitor`), leaving **19** user-defined geofences. `add` enforces
 * this cap and surfaces a `BGGeofenceError` for any geofence that doesn't fit,
 * instead of silently failing.
 *
 * Parity notes vs. Android (GMS):
 *  - **Initial ENTER**: GMS supports `INITIAL_TRIGGER_ENTER`. Conditions are added
 *    assuming `.unsatisfied`, so `CLMonitor` reports `.satisfied` for one the device
 *    is already inside — that is the initial ENTER.
 *  - **Dwell**: GMS dwell is OS-level and survives suspension. iOS has no native
 *    dwell, so we record the enter timestamp and fire DWELL from whichever comes
 *    first — a foreground Timer (fast path) or `evaluateDwell(now:location:)` driven
 *    by incoming location fixes (resilient to the Timer being suspended/coalesced).
 *
 * Geofences are persisted in UserDefaults and re-registered on startup.
 */
public final class GeofenceManager {

    public static let shared = GeofenceManager()

    /// 20 app-wide condition slots minus one reserved for `BGStationaryRegion`.
    private static let maxUserGeofences = 19

    // Invoked with the domain GeoEvent + the triggering platform location on each transition.
    public var eventListener: ((GeoEvent, BGLocation?) -> Void)?

    /// CLMonitor throws on a non-alphanumeric name.
    private static let monitorName = "gachlabGeofences"
    private var monitor: CLMonitorGeofenceBackend!
    private var geofences: [String: BGGeofence] = [:]

    /// Geofences handed to `CLMonitor` (synchronous mirror of its identifiers, which
    /// are only readable asynchronously). Used to enforce the cap.
    private var monitoredIds: Set<String> = []
    /// Geofences the device is currently inside — dedups repeated `.satisfied`
    /// reports (e.g. on re-registration at launch).
    ///
    /// Persisted: an EXIT is only emitted for a region we were inside, and the
    /// launch that matters most is a fresh process woken FOR that exit. Kept in
    /// memory alone, the set is empty there and the exit is taken for an initial
    /// "outside" reading and dropped.
    private var insideRegions: Set<String> = [] {
        didSet { UserDefaults.standard.set(Array(insideRegions), forKey: Self.insideKey) }
    }
    /// Enter timestamp per pending-dwell region; the single source of truth that a
    /// DWELL is still owed (cleared once fired, on exit, or on removal). Persisted
    /// for the same reason: a dwell owed when the process went away is still owed.
    private var dwellEnterAt: [String: Date] = [:] {
        didSet {
            UserDefaults.standard.set(dwellEnterAt.mapValues { $0.timeIntervalSince1970 }, forKey: Self.dwellKey)
        }
    }
    private var dwellTimers: [String: Timer] = [:]

    private static let userDefaultsKey = "gachlab_geofences"
    private static let insideKey = "gachlab_geofences_inside"
    private static let dwellKey = "gachlab_geofences_dwell_since"

    private init() {
        loadFromDefaults()
        monitor = CLMonitorGeofenceBackend(
            name: Self.monitorName,
            onState: { [weak self] id, inside in self?.handleState(id: id, inside: inside) },
            onError: { id, message in Self.postError(id: id, message: message) }
        )
        Self.releaseRegionsFromEarlierVersions(ids: Set(geofences.keys))
        monitor.prune(keeping: Set(geofences.keys))
        reRegisterMonitored()
        // A dwell that was owed when the last process ended: its timer died with
        // it. Fires at the latest one loitering delay from now, or earlier from
        // `evaluateDwell` once a fix shows the delay has passed.
        dwellEnterAt.keys.compactMap { geofences[$0] }.forEach { startDwellTimer(for: $0) }
    }

    // MARK: - Public API

    public func add(_ incoming: [BGGeofence]) {
        incoming.forEach { geofences[$0.id] = $0 }
        persistToDefaults()
        incoming.forEach { startMonitoring($0) }
    }

    public func remove(_ ids: [String]?) {
        let toRemove = ids ?? Array(geofences.keys)
        toRemove.forEach { id in
            geofences.removeValue(forKey: id)
            cancelDwellTimer(for: id)
            dwellEnterAt.removeValue(forKey: id)
            insideRegions.remove(id)
            monitoredIds.remove(id)
        }
        persistToDefaults()
        monitor.remove(ids: toRemove)
    }

    public func getAll() -> [BGGeofence] { Array(geofences.values) }

    /// Resilient dwell check. Called with each incoming location fix so DWELL still
    /// fires when the app was suspended and the per-region Timer never ran. Fires at
    /// most once per dwell, coordinated with the Timer via `dwellEnterAt`.
    public func evaluateDwell(now: Date, location: BGLocation?) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            // Snapshot the due ids BEFORE firing — fireDwellIfPending mutates
            // dwellEnterAt, which must not happen while iterating it.
            let due = self.dwellEnterAt.compactMap { (id, enterAt) -> String? in
                guard let gf = self.geofences[id] else { return nil }
                let elapsedMs = now.timeIntervalSince(enterAt) * 1000.0
                return elapsedMs >= Double(gf.loiteringDelay) ? id : nil
            }
            due.forEach { self.fireDwellIfPending($0, location: location) }
        }
    }

    // MARK: - Transition handling (idempotent)

    /// `CLMonitor` state for a condition: inside → ENTER, outside → EXIT (if we were inside).
    private func handleState(id: String, inside: Bool) {
        guard let gf = geofences[id] else { return }
        if inside { handleEntered(gf) } else { handleExited(gf) }
    }

    private func handleEntered(_ gf: BGGeofence) {
        guard !insideRegions.contains(gf.id) else { return }
        insideRegions.insert(gf.id)
        if gf.notifyOnEntry { fire(.enter, id: gf.id, location: nil) }
        if gf.notifyOnDwell {
            dwellEnterAt[gf.id] = Date()
            startDwellTimer(for: gf)
        }
    }

    private func handleExited(_ gf: BGGeofence) {
        let wasInside = insideRegions.remove(gf.id) != nil
        cancelDwellTimer(for: gf.id)
        dwellEnterAt.removeValue(forKey: gf.id)
        // Only a real boundary exit (we were inside) emits EXIT — an initial
        // `.outside` determination must not.
        if wasInside && gf.notifyOnExit { fire(.exit, id: gf.id, location: nil) }
    }

    // MARK: - Private helpers

    private func startMonitoring(_ gf: BGGeofence) {
        // Enforce the app-wide cap (re-adding an already-monitored id just replaces).
        if !monitoredIds.contains(gf.id) && monitoredIds.count >= Self.maxUserGeofences {
            Self.postError(
                id: gf.id,
                message: "iOS geofence limit reached (max \(Self.maxUserGeofences)); not monitoring \(gf.id)"
            )
            return
        }

        monitor.add(id: gf.id, latitude: gf.latitude, longitude: gf.longitude, radius: gf.radius)
        monitoredIds.insert(gf.id)
    }

    /// One-time cleanup, not a monitoring path: plugin versions before `CLMonitor`
    /// registered geofences as legacy `CLCircularRegion`s, which iOS keeps across app
    /// updates — holding slots and waking the app. Stop ours (only our geofence ids:
    /// the stationary region lives in the same app-wide set).
    private static func releaseRegionsFromEarlierVersions(ids: Set<String>) {
        let manager = LocationManagerFactory.make()
        manager.monitoredRegions
            .filter { ids.contains($0.identifier) }
            .forEach { manager.stopMonitoring(for: $0) }
    }

    private static func postError(id: String, message: String) {
        NotificationCenter.default.post(
            name: .BGGeofenceError,
            object: nil,
            userInfo: ["id": id, "message": message]
        )
    }

    private func reRegisterMonitored() {
        geofences.values.forEach { startMonitoring($0) }
    }

    private func startDwellTimer(for gf: BGGeofence) {
        cancelDwellTimer(for: gf.id)
        let delay = TimeInterval(gf.loiteringDelay) / 1000.0
        let id = gf.id
        DispatchQueue.main.async {
            self.dwellTimers[id] = Timer.scheduledTimer(
                withTimeInterval: delay,
                repeats: false
            ) { [weak self] _ in
                self?.fireDwellIfPending(id, location: nil)
            }
        }
    }

    private func cancelDwellTimer(for id: String) {
        DispatchQueue.main.async {
            self.dwellTimers[id]?.invalidate()
            self.dwellTimers.removeValue(forKey: id)
        }
    }

    /// Fire DWELL at most once: `dwellEnterAt[id]` being present is the guard that a
    /// dwell is still owed. Whichever path (Timer or evaluateDwell) arrives first wins.
    private func fireDwellIfPending(_ id: String, location: BGLocation?) {
        guard dwellEnterAt[id] != nil else { return }
        dwellEnterAt.removeValue(forKey: id)
        cancelDwellTimer(for: id)
        fire(.dwell, id: id, location: location)
    }

    private func fire(_ transition: GeofenceTransition, id: String, location: BGLocation?) {
        eventListener?(GeoEvent(geofenceId: id, transition: transition), location)
    }

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    private func persistToDefaults() {
        let data = geofences.values.compactMap { try? JSONEncoder().encode($0) }
        UserDefaults.standard.set(data, forKey: Self.userDefaultsKey)
    }

    private func loadFromDefaults() {
        let defaults = UserDefaults.standard
        (defaults.array(forKey: Self.userDefaultsKey) as? [Data] ?? []).forEach {
            if let gf = try? JSONDecoder().decode(BGGeofence.self, from: $0) {
                geofences[gf.id] = gf
            }
        }
        // Only for geofences that still exist: the list can be cleared without
        // this manager (the example app's UI-test reset does exactly that).
        let inside = defaults.stringArray(forKey: Self.insideKey) ?? []
        insideRegions = Set(inside.filter { geofences[$0] != nil })
        let dwell = defaults.dictionary(forKey: Self.dwellKey) as? [String: Double] ?? [:]
        dwellEnterAt = dwell
            .filter { geofences[$0.key] != nil }
            .mapValues { Date(timeIntervalSince1970: $0) }
    }
}
