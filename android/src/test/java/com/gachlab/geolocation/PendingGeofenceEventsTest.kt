// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

package com.gachlab.geolocation

import android.content.Context
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Geofence transitions that arrive with no plugin attached — Play services
 * starting the process by broadcast — are stored and handed over at the next
 * plugin load instead of dropped. Same contract as iOS `NativeBootstrapTests`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class PendingGeofenceEventsTest {

    private lateinit var context: Context

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        GeofenceManager.eventListener = null
        PendingGeofenceEvents.drain(context)
    }

    @After
    fun tearDown() {
        GeofenceManager.eventListener = null
        PendingGeofenceEvents.drain(context)
    }

    @Test
    fun storedEventsComeBackOldestFirstAndOnlyOnce() {
        PendingGeofenceEvents.append(context, ServiceEvent.GeofenceEnter("a", null))
        PendingGeofenceEvents.append(context, ServiceEvent.GeofenceExit("b", null))

        val drained = PendingGeofenceEvents.drain(context)
        assertEquals(listOf("a", "b"), drained.map { it.getString("id") })
        assertEquals(listOf("enter", "exit"), drained.map { it.getString("action") })
        assertTrue(PendingGeofenceEvents.drain(context).isEmpty())
    }

    @Test
    fun theStoreKeepsOnlyTheNewestEvents() {
        val total = PendingGeofenceEvents.MAX_EVENTS + 5
        repeat(total) { PendingGeofenceEvents.append(context, ServiceEvent.GeofenceDwell("g$it", null)) }

        val ids = PendingGeofenceEvents.drain(context).map { it.getString("id") }
        assertEquals(PendingGeofenceEvents.MAX_EVENTS, ids.size)
        assertEquals("g5", ids.first())
        assertEquals("g${total - 1}", ids.last())
    }

    @Test
    fun aStoredEventKeepsItsLocation() {
        val loc = BGLocation().apply { latitude = 1.5; longitude = 2.0 }
        PendingGeofenceEvents.append(context, ServiceEvent.GeofenceEnter("a", loc))

        val stored = PendingGeofenceEvents.drain(context).single()
        assertEquals(1.5, stored.getJSONObject("location").getDouble("latitude"), 0.0)
    }

    @Test
    fun onlyTransitionsAreStored() {
        PendingGeofenceEvents.append(context, ServiceEvent.GeofenceError("a", "boom"))
        assertTrue(PendingGeofenceEvents.drain(context).isEmpty())
    }

    @Test
    fun aTransitionWithNoListenerIsStored() {
        GeofenceManager.dispatch(context, ServiceEvent.GeofenceExit("home", null))

        val stored = PendingGeofenceEvents.drain(context).single()
        assertEquals("home", stored.getString("id"))
        assertEquals("exit", stored.getString("action"))
    }

    @Test
    fun aTransitionWithAListenerGoesToItAndIsNotStored() {
        var heard: ServiceEvent? = null
        GeofenceManager.eventListener = { heard = it }

        GeofenceManager.dispatch(context, ServiceEvent.GeofenceEnter("home", null))

        assertEquals(ServiceEvent.GeofenceEnter("home", null), heard)
        assertTrue(PendingGeofenceEvents.drain(context).isEmpty())
    }

    @Test
    fun eventNames() {
        assertEquals("geofenceEnter", GeofenceEventPayload.eventName("ENTER"))
        assertEquals("geofenceExit", GeofenceEventPayload.eventName("exit"))
        assertEquals("geofenceDwell", GeofenceEventPayload.eventName("dwell"))
        assertNull(GeofenceEventPayload.toJson(ServiceEvent.ServiceStopped))
    }
}
