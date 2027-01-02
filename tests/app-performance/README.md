# Launch and Settings performance

These opt-in XCTest cases cover ordinary UI use. They do not apply tweaks.
They are not part of the default build. Add AppPerformanceTests.swift to a
local iOS UI Testing Bundle targeting the app, then run each test from Xcode.
Use a clean test device with no queued actions, English selected, onboarding
dismissed and the Settings tab visible. Use the same installed content,
appearance, text size, network conditions and build configuration for both
revisions. Run without a debugger and disable parallel testing.

## Reading the results

- Launch measures process launch until responsive. This includes repeated
  launches with warm caches. Do not label the result a cold boot.
- Settings measures one upward swipe. The scroll signpost metric describes
  deceleration. The memory metric targets the app during the measured interval.
  The return gesture is outside that interval. Inspect the first run to confirm
  the same starting row and scroll distance. Discard a run if a modal appears,
  the starting position changes or no scroll signpost is recorded.
- Record the commit, device model, OS build, Xcode version, thermal state,
  sample count and raw per-iteration values with their units. Keep the
  xcresult private because screenshots can contain personal information.
  Alternate baseline and candidate runs. Compare the medians and spread for
  each metric separately. Repeat surprising results before reporting them.

## Energy on a physical device

Use Instruments' Power Profiler on a supported iPhone. Fix brightness, network
and power source. Let the device cool to its normal thermal state. Record
one minute idle in Settings, then one minute of alternating up and down
swipes at five-second intervals. Repeat the same sequence for both revisions,
reversing their order on the next pair. These timings define the workload.
Record actual durations, swipe counts, system activity and the units shown by
Instruments. Keep idle and scrolling intervals separate. Report device-wide
measurements as such. Do not infer battery life from simulator timing or memory
samples. If the instrument is unavailable, mark energy unmeasured.
