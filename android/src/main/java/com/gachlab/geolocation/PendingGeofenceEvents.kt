// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

package com.gachlab.geolocation

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * The one shape of a geofence event for JavaScript, built in one place so the
 * live path and the replay of stored events cannot drift apart. Same shape as
 * iOS `GeofenceEventPayload`.
 */
object GeofenceEventPayload {

    /** `id`, `action` and, when known, `location`; null for anything that is not a transition. */
    fun toJson(event: ServiceEvent): JSONObject? {
        val (id, action, loc) = when (event) {
            is ServiceEvent.GeofenceEnter -> Triple(event.geofenceId, "enter", event.loc)
            is ServiceEvent.GeofenceExit  -> Triple(event.geofenceId, "exit", event.loc)
            is ServiceEvent.GeofenceDwell -> Triple(event.geofenceId, "dwell", event.loc)
            else -> return null
        }
        return JSONObject().apply {
            put("id", id)
            put("action", action)
            loc?.let { put("location", it.toJSONObjectWithId()) }
        }
    }

    /** The listener name for a payload's `action`. */
    fun eventName(action: String): String = when (action.lowercase()) {
        "enter" -> "geofenceEnter"
        "exit"  -> "geofenceExit"
        else    -> "geofenceDwell"
    }
}

/**
 * Geofence transitions that arrived while no plugin was attached to hear them,
 * kept until the next plugin load hands them to JavaScript.
 *
 * Play services delivers a transition by broadcast, which can start the process
 * on its own — no Activity, no bridge, no listener — and that process may end
 * before any of them appear. So the store is persisted, and bounded (oldest
 * dropped first) so a flapping geofence on an app nobody opens cannot grow it
 * without limit. Same contract as iOS `PendingGeofenceEvents`.
 */
object PendingGeofenceEvents {
    private const val PREFS = "gachlab_gf_pending"
    private const val KEY = "events"
    const val MAX_EVENTS = 50
    private val lock = Any()

    fun append(context: Context, event: ServiceEvent) {
        val payload = GeofenceEventPayload.toJson(event) ?: return
        synchronized(lock) {
            val prefs = prefs(context)
            val stored = read(prefs.getString(KEY, null))
            stored.add(payload)
            val kept = stored.takeLast(MAX_EVENTS)
            // commit, not apply: the receiver's process may be gone right after.
            prefs.edit().putString(KEY, JSONArray(kept).toString()).commit()
        }
    }

    /** Takes every stored event, oldest first, and forgets them. */
    fun drain(context: Context): List<JSONObject> = synchronized(lock) {
        val prefs = prefs(context)
        val stored = read(prefs.getString(KEY, null))
        prefs.edit().remove(KEY).commit()
        stored
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun read(json: String?): MutableList<JSONObject> {
        if (json == null) return mutableListOf()
        return try {
            val arr = JSONArray(json)
            MutableList(arr.length()) { arr.getJSONObject(it) }
        } catch (e: Exception) {
            mutableListOf()
        }
    }
}
