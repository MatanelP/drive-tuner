package com.drivetuner.drive_tuner

import androidx.media3.common.Player
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackRangeTest {
    @Test
    fun `bounded range maps clip positions to the absolute editor timeline`() {
        val range = PlaybackRange.resolve(startMs = 10_000, endMs = 20_000)

        assertTrue(range.isBounded)
        assertEquals(10_000, range.startMs)
        assertEquals(20_000, range.endMs)
        assertEquals(10_000, range.initialPositionMs)
        assertEquals(20_000, range.absoluteEndForPlayableDuration(10_000))
        assertEquals(20_000, range.absoluteEndForPlayableDuration(60_000))
        assertEquals(18_000, range.absoluteEndForPlayableDuration(8_000))
        assertEquals(10_000, range.toAbsolute(-500, knownEndMs = 20_000))
        assertEquals(12_500, range.toAbsolute(2_500, knownEndMs = 20_000))
        assertEquals(20_000, range.toAbsolute(30_000, knownEndMs = 20_000))
        assertEquals(0L, range.toRelative(5_000, knownEndMs = 20_000))
        assertEquals(2_500L, range.toRelative(12_500, knownEndMs = 20_000))
        assertEquals(10_000L, range.toRelative(30_000, knownEndMs = 20_000))
        assertEquals(8_000L, range.toRelative(30_000, knownEndMs = 18_000))
    }

    @Test
    fun `missing or non-increasing end preserves unbounded start seek behavior`() {
        for (end in listOf<Int?>(null, 0, 4_999, 5_000)) {
            val range = PlaybackRange.resolve(startMs = 5_000, endMs = end)

            assertFalse(range.isBounded)
            assertEquals(0, range.startMs)
            assertNull(range.endMs)
            assertEquals(5_000, range.initialPositionMs)
            assertEquals(60_000, range.absoluteEndForPlayableDuration(60_000))
            assertEquals(0L, range.toRelative(-1, knownEndMs = 60_000))
            assertEquals(60_000L, range.toRelative(70_000, knownEndMs = 60_000))
        }
    }

    @Test
    fun `unknown duration retains requested bounded end`() {
        val range = PlaybackRange.resolve(startMs = 40_000, endMs = 50_000)

        assertEquals(50_000, range.absoluteEndForPlayableDuration(-1))
        assertEquals(40_000, range.clampAbsolute(0, knownEndMs = 0))
        assertEquals(50_000, range.clampAbsolute(90_000, knownEndMs = 0))
    }

    @Test
    fun `full project clips are sliced by virtual timeline selection`() {
        val timeline = PlaybackClipTimeline.resolve(
            clips = listOf(
                SourceClipRange(0, 3_000),
                SourceClipRange(8_000, 10_000),
            ),
            startMs = 1_500,
            endMs = 4_500,
        )

        assertEquals(5_000, timeline.projectDurationMs)
        assertEquals(1_500, timeline.rangeStartMs)
        assertEquals(4_500, timeline.rangeEndMs)
        assertEquals(
            listOf(
                PlaybackClipSegment(1_500, 3_000, 1_500, 3_000),
                PlaybackClipSegment(8_000, 9_500, 3_000, 4_500),
            ),
            timeline.segments,
        )
        assertEquals(2_000, timeline.toAbsolute(0, 500))
        assertEquals(3_250, timeline.toAbsolute(1, 250))
        assertEquals(4_500, timeline.toAbsolute(1, 99_000))
    }

    @Test
    fun `clip timeline seek maps exact boundary to the following item`() {
        val timeline = PlaybackClipTimeline.resolve(
            clips = listOf(
                SourceClipRange(0, 3_000),
                SourceClipRange(8_000, 10_000),
            ),
            startMs = 1_500,
            endMs = 4_500,
        )

        assertEquals(PlaybackSeekTarget(0, 0), timeline.seekTarget(0))
        assertEquals(PlaybackSeekTarget(0, 1_499), timeline.seekTarget(2_999))
        assertEquals(PlaybackSeekTarget(1, 0), timeline.seekTarget(3_000))
        assertEquals(PlaybackSeekTarget(1, 1_500), timeline.seekTarget(9_000))
    }

    @Test
    fun `non-increasing sequence end plays from start through full project`() {
        val timeline = PlaybackClipTimeline.resolve(
            clips = listOf(
                SourceClipRange(0, 3_000),
                SourceClipRange(8_000, 10_000),
            ),
            startMs = 2_000,
            endMs = 2_000,
        )

        assertEquals(2_000, timeline.rangeStartMs)
        assertEquals(5_000, timeline.rangeEndMs)
        assertEquals(3_000, timeline.segments.sumOf { it.durationMs })
    }

    @Test
    fun `sequence loop repeats the whole playlist`() {
        assertEquals(Player.REPEAT_MODE_ALL, playbackRepeatMode(true, clipSequence = true))
        assertEquals(Player.REPEAT_MODE_ONE, playbackRepeatMode(true, clipSequence = false))
        assertEquals(Player.REPEAT_MODE_OFF, playbackRepeatMode(false, clipSequence = true))
    }

    @Test
    fun `seek queue keeps active seek and only latest queued request`() {
        val queue = LatestSeekQueue()
        val first = PlayerSeekRequest(1_000, 1)
        val replaced = PlayerSeekRequest(2_000, 2)
        val latest = PlayerSeekRequest(3_000, 3)

        assertTrue(queue.enqueue(first))
        assertFalse(queue.enqueue(replaced))
        assertFalse(queue.enqueue(latest))
        assertEquals(first, queue.finishActive())
        assertEquals(latest, queue.active)
        assertEquals(latest, queue.finishActive())
        assertNull(queue.active)
    }

    @Test
    fun `clearing seek queue drops active and queued requests`() {
        val queue = LatestSeekQueue()
        queue.enqueue(PlayerSeekRequest(1_000, 1))
        queue.enqueue(PlayerSeekRequest(2_000, 2))

        queue.clear()

        assertNull(queue.active)
        assertNull(queue.finishActive())
    }
}
