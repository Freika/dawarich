// At 1x one real minute plays in one second.
const REAL_MS_PER_REPLAY_MS = 60
// ponytail: a gap between points longer than 5 minutes (a night at home, a
// tracker switched off) plays as 5 minutes: 5 s at 1x, 0.5 s at 10x. The
// marker never stands still for long, and the speed still applies.
const MAX_GAP_MS = 5 * 60 * 1000
// A frame later than this (a hidden tab, a stalled device) counts as this
// long, so the replay resumes where it paused instead of racing through the
// skipped time, and a slow device still moves the marker.
const MAX_FRAME_GAP_MS = 250

/**
 * Replay playback: play/pause, speed, segment timing and the animation frame.
 * Mixed into ReplayPanel; `this` is the ReplayPanel.
 */
export const playback = {
  togglePlayback() {
    if (this.replayActive) {
      this.stopPlayback()
    } else {
      this.startPlayback()
    }
  },

  speedChange(event) {
    const speeds = [1, 2, 5, 10]
    this.replaySpeed = speeds[parseInt(event.target.value, 10) - 1] || 2
    if (this.c.hasReplaySpeedLabelTarget) {
      this.c.replaySpeedLabelTarget.textContent = `${this.replaySpeed}x`
    }
    this.rescaleSegment()
  },

  rescaleSegment() {
    if (!this.replayActive || !this.replayPoints) return
    const previousDuration = this.replaySegmentDurationMs
    const currentPoint = this.replayPoints[this.replayPointIndex]
    const nextPoint = this.replayPoints[this.replayPointIndex + 1]
    this.replaySegmentDurationMs = this.segmentDurationMs(
      currentPoint,
      nextPoint,
    )
    if (previousDuration > 0) {
      const now = performance.now()
      const progress = Math.min(
        (now - this.replayLastTime) / previousDuration,
        1,
      )
      this.replayLastTime = now - progress * this.replaySegmentDurationMs
    }
  },

  startPlayback() {
    if (this.replayActive) return
    if (!this.replayManager || !this.c.hasReplayScrubberTarget) return

    const currentDay = this.replayManager.getCurrentDay()
    if (!currentDay) return
    const dayPoints = this.replayManager.getPointsForDay(currentDay)
    if (dayPoints.length === 0) return

    this.replayActive = true
    this.replaySpeed = this.replaySpeed || 2
    this.replayPoints = dayPoints
    this.replayPointIndex = 0
    this.userPanned = false
    this.setFollowActive(true)

    const currentMinute = this.scrubberMinute
    for (let i = 0; i < dayPoints.length; i++) {
      const pointTime = this.parseTimestamp(
        this.replayManager.getTimestamp(dayPoints[i]),
      )
      if (pointTime) {
        const date = new Date(pointTime)
        if (this.replayManager.minuteOfDay(date) >= currentMinute) {
          this.replayPointIndex = i
          break
        }
      }
    }

    const startPoint = dayPoints[this.replayPointIndex]
    const nextPoint = dayPoints[this.replayPointIndex + 1]
    this.replayCurrentCoords = startPoint
      ? this.replayManager.getCoordinates(startPoint)
      : null
    this.replayNextCoords = nextPoint
      ? this.replayManager.getCoordinates(nextPoint)
      : this.replayCurrentCoords
    this.replaySegmentDurationMs = this.segmentDurationMs(startPoint, nextPoint)

    if (startPoint) {
      this.showMarker(startPoint)
      this.flyToPoint(startPoint, true)
      this.highlightPoint(startPoint)
    }

    this.setPlayingState(true)
    this.replayLastTime = performance.now()
    this.replayFrameTime = this.replayLastTime
    this.replayPointsSinceHighlight = 0
    this.frame()
  },

  stopPlayback() {
    if (this.replayActive === undefined) return
    this.replayActive = false
    if (this.replayAnimationId) {
      cancelAnimationFrame(this.replayAnimationId)
      this.replayAnimationId = null
    }
    this.setPlayingState(false)
  },

  setPlayingState(playing) {
    if (this.c.hasReplayPlayButtonTarget) {
      this.c.replayPlayButtonTarget.classList.toggle("playing", playing)
    }
    if (this.c.hasReplayPlayIconTarget) {
      this.c.replayPlayIconTarget.classList.toggle("hidden", playing)
    }
    if (this.c.hasReplayPauseIconTarget) {
      this.c.replayPauseIconTarget.classList.toggle("hidden", !playing)
    }
    if (this.onPlayStateChange) this.onPlayStateChange(playing)
  },

  initPlayback() {
    this.replayActive = false
    this.replaySpeed = 2
    this.replayPoints = []
    this.replayPointIndex = 0
    this.replayLastTime = 0
    this.replayFrameTime = 0
    this.replayPointsSinceHighlight = 0
    this.replayAnimationId = null
    this.replayCurrentCoords = null
    this.replayNextCoords = null
    this.replaySegmentDurationMs = 0
    this.userPanned = false
    this.setFollowActive(false)
    if (this.c.hasReplaySpeedLabelTarget)
      this.c.replaySpeedLabelTarget.textContent = "2x"
    if (this.c.hasReplaySpeedSliderTarget)
      this.c.replaySpeedSliderTarget.value = 2
  },

  // Replay time from one point to the next: the real gap, capped, divided by
  // the speed. Points closer than a frame are passed several per frame.
  segmentDurationMs(currentPoint, nextPoint) {
    const fallback = 500 / this.replaySpeed
    if (!currentPoint || !nextPoint || !this.replayManager) return fallback
    const start = this.parseTimestamp(
      this.replayManager.getTimestamp(currentPoint),
    )
    const end = this.parseTimestamp(this.replayManager.getTimestamp(nextPoint))
    if (!start || !end) return fallback
    const gap = Math.min(Math.max(end - start, 0), MAX_GAP_MS)
    return gap / (REAL_MS_PER_REPLAY_MS * this.replaySpeed)
  },

  frame() {
    if (!this.replayActive) return

    const now = performance.now()
    const frameGap = now - this.replayFrameTime
    if (frameGap > MAX_FRAME_GAP_MS) {
      this.replayLastTime = Math.min(
        this.replayLastTime + frameGap - MAX_FRAME_GAP_MS,
        now,
      )
    }
    this.replayFrameTime = now

    // Pass every point whose segment ended before this frame, carrying the
    // remainder, so a high speed moves the marker past several points a frame.
    // When the replay runs out of points, the marker and readouts still show
    // the last point it reached.
    let passed = 0
    let reached = null
    while (now - this.replayLastTime >= this.replaySegmentDurationMs) {
      this.replayLastTime += this.replaySegmentDurationMs
      if (!this.advancePoint()) {
        if (reached) {
          this.showReachedPoint(reached, passed)
          const { lon, lat } = this.replayManager.getCoordinates(reached)
          this.showMarkerAt(lon, lat)
        }
        return
      }
      reached = this.replayPoints[this.replayPointIndex]
      passed++
    }
    if (reached) this.showReachedPoint(reached, passed)

    const progress = (now - this.replayLastTime) / this.replaySegmentDurationMs

    if (this.replayCurrentCoords && this.replayNextCoords) {
      const lon =
        this.replayCurrentCoords.lon +
        (this.replayNextCoords.lon - this.replayCurrentCoords.lon) * progress
      const lat =
        this.replayCurrentCoords.lat +
        (this.replayNextCoords.lat - this.replayCurrentCoords.lat) * progress
      this.showMarkerAt(lon, lat)
      this.panToFollow(lon, lat)
    }

    const revealCur = this.replayPoints?.[this.replayPointIndex]
    const revealNext = this.replayPoints?.[this.replayPointIndex + 1]
    if (revealCur) {
      const curTs = this.parseTimestamp(
        this.replayManager.getTimestamp(revealCur),
      )
      const nextTs = revealNext
        ? this.parseTimestamp(this.replayManager.getTimestamp(revealNext))
        : curTs
      this.updateRevealedPhotos(curTs + (nextTs - curTs) * progress)
    }

    this.replayAnimationId = requestAnimationFrame(() => this.frame())
  },

  // Moves to the next point, rolling over to the next day. False when the
  // replay ran out of points and stopped.
  advancePoint() {
    this.replayPointIndex++

    if (this.replayPointIndex >= this.replayPoints.length) {
      if (!this.replayManager.canGoNext()) {
        this.stopPlayback()
        return false
      }
      this.replayManager.nextDay()
      this.updateDayDisplay()
      this.updateDayCount()
      this.renderDensity()
      this.syncAccordion()
      this.replayPoints = this.replayManager.getPointsForDay(
        this.replayManager.getCurrentDay(),
      )
      this.replayPointIndex = 0
      this.resetReplayPhotos()
    }

    const currentPoint = this.replayPoints[this.replayPointIndex]
    if (!currentPoint) {
      this.stopPlayback()
      return false
    }
    const nextPoint = this.replayPoints[this.replayPointIndex + 1]

    this.replayCurrentCoords = this.replayManager.getCoordinates(currentPoint)
    this.replayNextCoords = nextPoint
      ? this.replayManager.getCoordinates(nextPoint)
      : this.replayCurrentCoords
    this.replaySegmentDurationMs = this.segmentDurationMs(
      currentPoint,
      nextPoint,
    )
    return true
  },

  // Readouts for the point the replay reached; once a frame, however many
  // points it passed.
  showReachedPoint(currentPoint, passed) {
    this.updateSpeedDisplay(this.getPointVelocity(currentPoint))

    const pointTime = this.parseTimestamp(
      this.replayManager.getTimestamp(currentPoint),
    )
    if (pointTime) {
      const minute = this.replayManager.minuteOfDay(new Date(pointTime))
      this.setScrubber(minute)
      this.updateTimeDisplay(minute, false)
    }

    this.replayPointsSinceHighlight += passed
    if (this.replayPointsSinceHighlight >= 5) {
      this.replayPointsSinceHighlight = 0
      this.highlightPoint(currentPoint)
    }
    this.hideCycleControls()
  },
}
