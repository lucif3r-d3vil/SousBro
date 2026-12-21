package dev.sousbro.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BootRescheduleTest {
    private val now = BootReschedule.parseUtcMillis("2026-12-21T10:00:00.000Z")!!

    private fun timer(id: String, endsAt: Long?, label: String = "Simmer") =
        SavedTimer(id = id, label = label, recipeId = "r1", recipeTitle = "Dal", step = 2, endsAtMillis = endsAt)

    @Test
    fun parsesDartUtcIsoStrings() {
        assertEquals(1797847200000L, now)
        assertEquals(now + 123, BootReschedule.parseUtcMillis("2026-12-21T10:00:00.123Z"))
        assertEquals(now + 123, BootReschedule.parseUtcMillis("2026-12-21T10:00:00.123456Z"))
        assertEquals(now, BootReschedule.parseUtcMillis("2026-12-21T10:00:00Z"))
        assertNull(BootReschedule.parseUtcMillis("2026-12-21 10:00"))
        assertNull(BootReschedule.parseUtcMillis("2026-12-21T10:00:00.000+05:30"))
    }

    @Test
    fun reschedulesFutureTimersAndDropsExpiredOnes() {
        val future = timer("a", now + 60_000)
        val past = timer("b", now - 1)
        val exactlyNow = timer("c", now)
        val paused = timer("d", null)
        val plan = BootReschedule.plan(listOf(future, past, exactlyNow, paused), now)
        assertEquals(listOf(future), plan.reschedule)
        assertEquals(listOf(past, exactlyNow), plan.expired)
        assertEquals(listOf(future, paused), plan.keep)
    }

    @Test
    fun pausedTimersAreKeptButNotScheduled() {
        val plan = BootReschedule.plan(listOf(timer("p", null)), now)
        assertEquals(emptyList<SavedTimer>(), plan.reschedule)
        assertEquals(emptyList<SavedTimer>(), plan.expired)
        assertEquals(1, plan.keep.size)
    }

    @Test
    fun oneSummaryNotificationForAllExpiredTimers() {
        assertNull(BootReschedule.summary(emptyList()))
        assertEquals(
            "Timer finished while the phone was off" to "Simmer (Dal)",
            BootReschedule.summary(listOf(timer("a", now - 5))),
        )
        val (title, text) = BootReschedule.summary(listOf(timer("a", 0), timer("b", 0, label = "Rest")))!!
        assertEquals("2 timers finished while the phone was off", title)
        assertEquals("Simmer (Dal), Rest (Dal)", text)
    }
}
