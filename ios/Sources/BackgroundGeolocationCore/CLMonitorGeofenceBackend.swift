// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

import Foundation
import CoreLocation

/**
 * Geofence monitoring on top of `CLMonitor` — the plugin's only geofence path
 * (the plugin requires iOS 17).
 *
 * `CLMonitor` is Apple's replacement for `CLLocationManager` region monitoring. Platform
 * refusals (`conditionUnsupported`, `conditionLimitExceeded`, authorization) come
 * back as errors instead of a condition that silently never fires — the iOS 27.2
 * simulator, for one, reports every circular condition as unsupported.
 *
 * Conditions are added with `assuming: .unsatisfied`, so a device that is already
 * inside reports `.satisfied` right away — that is the initial ENTER GMS delivers
 * with `INITIAL_TRIGGER_ENTER`.
 *
 * `CLMonitor` is an actor that is created asynchronously; every operation is
 * chained so add/remove keep their call order even before the monitor exists.
 * State changes are reported on the main thread.
 */
final class CLMonitorGeofenceBackend {

    /// `true` = inside, `false` = outside. Called on the main thread.
    typealias StateHandler = (_ id: String, _ inside: Bool) -> Void
    /// Called on the main thread with a geofence id and a human-readable reason.
    typealias ErrorHandler = (_ id: String, _ message: String) -> Void

    private let monitorTask: Task<CLMonitor, Never>
    private var opChain: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?

    init(name: String, onState: @escaping StateHandler, onError: @escaping ErrorHandler) {
        let monitorTask = Task { await CLMonitor(name) }
        self.monitorTask = monitorTask
        eventsTask = Task {
            let monitor = await monitorTask.value
            do {
                for try await event in await monitor.events {
                    let id = event.identifier
                    if let message = Self.failureMessage(for: event) {
                        DispatchQueue.main.async { onError(id, message) }
                        continue
                    }
                    guard let inside = Self.inside(for: event.state) else { continue }
                    DispatchQueue.main.async { onState(id, inside) }
                }
            } catch {
                // The event stream only ends when the monitor is torn down.
            }
        }
    }

    deinit { eventsTask?.cancel() }

    /// `assumingInside: false` (geofences) makes a device already inside report
    /// `.satisfied` → initial ENTER. `true` (the stationary area, added where the device
    /// stands) reports only the move out, as `.unsatisfied`.
    func add(id: String, latitude: Double, longitude: Double, radius: Double, assumingInside: Bool = false) {
        let center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        enqueue { monitor in
            let condition = CLMonitor.CircularGeographicCondition(center: center, radius: radius)
            await monitor.add(condition, identifier: id, assuming: assumingInside ? .satisfied : .unsatisfied)
        }
    }

    func remove(ids: [String]) {
        enqueue { monitor in
            for id in ids { await monitor.remove(id) }
        }
    }

    /// Drops persisted conditions that are no longer wanted (`CLMonitor` keeps its
    /// conditions across launches under the same name).
    func prune(keeping wanted: Set<String>) {
        enqueue { monitor in
            for id in await monitor.identifiers where !wanted.contains(id) {
                await monitor.remove(id)
            }
        }
    }

    private func enqueue(_ op: @escaping (CLMonitor) async -> Void) {
        let previous = opChain
        let monitorTask = self.monitorTask
        opChain = Task {
            await previous?.value
            await op(await monitorTask.value)
        }
    }

    /// Maps a monitor state onto inside/outside; `nil` means "no transition to act on".
    static func inside(for state: CLMonitor.Event.State) -> Bool? {
        switch state {
        case .satisfied:   return true
        case .unsatisfied: return false
        // .unknown, and .unmonitored (iOS 17.2+): no position to act on.
        default:           return nil
        }
    }

    private static func failureMessage(for event: CLMonitor.Event) -> String? {
        guard #available(iOS 18.0, *) else { return nil }
        if event.conditionLimitExceeded { return "iOS geofence limit reached; not monitoring \(event.identifier)" }
        if event.conditionUnsupported { return "Geofence condition unsupported for \(event.identifier)" }
        if event.authorizationDenied || event.authorizationDeniedGlobally || event.authorizationRestricted {
            return "Location authorization does not allow geofencing (\(event.identifier))"
        }
        return nil
    }
}
