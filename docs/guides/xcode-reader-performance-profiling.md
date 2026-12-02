# Profiling Ambrosia’s Reader with Xcode

Use this guide to reproduce and capture reader CPU, energy, and memory issues
on the Mac. Source inspection identifies possible causes; a recording of the
running app is needed to establish which one is active.

## Before recording

1. Open `Ambrosia.xcodeproj`, select the `Ambrosia` scheme, and make sure the
   library and EPUB you want to use are available.
2. For measurements representative of normal use, use **Product → Profile**
   to launch a Release build under Instruments. A Debug build and attached
   debugger can change timing. Debug builds are still useful for the Memory
   Graph and temporary lifecycle logging.
3. Keep the library, EPUB, reader mode, and window setup the same between runs.
   Record the Mac model, macOS version, build configuration, library size, and
   whether semantic search is enabled.
4. Let launch-time work settle before taking the idle baseline. Library open
   can start AO3 extraction, Calibre series seeding, suggestion snapshot
   construction, and semantic-index loading.

## Capture CPU usage

1. In Xcode, choose **Product → Profile** and select **Time Profiler**.
2. Start recording with Ambrosia open and idle. Capture at least two minutes
   after background library work has settled.
3. Reproduce one action at a time: open an Email reader; switch between works;
   close a reader while an EPUB is loading; open a series; or leave a reader
   open but untouched.
4. Stop recording and inspect the heaviest call stacks. Separate Ambrosia code
   from WebKit, SQLite, NaturalLanguage, and other system frameworks. Use the
   call tree’s **Invert Call Tree** and **Hide System Libraries** options to
   find the Ambrosia call sites responsible for work.
5. Save the `.trace` recording with a name that includes the scenario and
   build, for example `Ambrosia-Release-EmailIdle-2026-11-30.trace`.

An idle reader should not continuously consume CPU. Short spikes during EPUB
parsing, layout, or indexing are expected; sustained activity after those jobs
finish needs investigation. Xcode’s Debug navigator CPU gauge is a quick signal,
while Time Profiler helps identify the sampled stacks. See [Apple’s Xcode CPU
and memory diagnostics](https://developer.apple.com/documentation/xcode/diagnosing-and-resolving-bugs-in-your-running-app).

## Capture energy and WebKit work

1. Profile with **Energy Log** (or **Power Profiler**, if that is the template
   exposed by the installed Xcode version).
2. Record an idle baseline, then separate runs with a reader open and with
   repeated Email work selection. Mark the time of each action in your notes.
3. Open Activity Monitor’s **Energy** tab during the same scenarios. Watch
   Ambrosia and WebKit content/helper processes. WebKit renders web content in
   a separate process, so Ambrosia’s process row alone may not reflect the
   reader’s total cost. Apple documents the [separate WebKit content
   process](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate%28_%3A%29?changes=latest_minor).
4. Compare idle CPU, wakeups, and energy impact after the EPUB is fully loaded.
   High energy only during loading suggests a finite task; high energy while
   untouched suggests repeated work or a live page that is still active.

Do not compare only a single Activity Monitor “Energy Impact” number. Compare
the same app state over the same time window and include related WebKit
processes.

## Capture memory and reader lifetime

### Xcode Memory Graph

1. Run Ambrosia from Xcode with the Debug configuration.
2. In Email view, select a work, select another work, and repeat several
   times. Also test closing a reader during a large EPUB load.
3. Click **Debug Memory Graph** in Xcode’s debug bar. Search the object list
   for `ReaderViewController`, `ReaderWindowController`, and WebKit view
   wrappers. Check whether old controllers remain strongly reachable after
   selection changes.
4. Repeat after closing all reader windows. A controller still retained while
   its EPUB task is running may be busy rather than leaked; check whether that
   task completes or cancels.

### Instruments Allocations and Leaks

Use **Allocations** to track live bytes and object counts across repeated
selection changes. Use **Leaks** to check for retain cycles. A rising high-water
mark alone is not proof of a leak: check live allocations after each selection
has settled, and include WebKit process memory in Activity Monitor or
Instruments. See [Apple’s memory profiling
guide](https://developer.apple.com/documentation/xcode/gathering-information-about-memory-use?changes=_7).

## Ambrosia reproduction checklist

Run each scenario separately and allow a settling period between actions.

| Scenario | What it can reveal |
| --- | --- |
| Library open, no reader, after indexing settles | Eager semantic-index loading or recurring library work |
| Reader loaded and untouched for five minutes | Repeating save, notification, or WebKit activity |
| Email: select several works, then leave idle | Reader replacement, old-view retention, recurring saves |
| Email: change selection while a large EPUB is loading | Uncancelled parse/image extraction tasks |
| Close a reader during load, then wait | Whether offscreen load work and controller retention stop |
| One series reader, then close it | Cost of parsing all works and retaining merged HTML |
| Semantic search enabled vs. disabled | Cost of eager `NLEmbedding` and vector-index loading |
| All reader windows closed | Whether timers, tasks, or WebKit pages remain active |

Record CPU, physical memory, live allocation trend, WebKit process count and
memory, energy impact, and whether the operation completed. Keep the `.trace`
files and notes together so a later code change can be compared against the
same sequence.

## Code areas to correlate with a trace

- `Ambrosia/Reader/ReaderViewController.swift`: detached EPUB loading, image
  extraction handoff, five-second `startAutoSave()`, and `flushPosition()`.
- `Ambrosia/Database/LibrarySession.swift`: library-open jobs and semantic
  engine loading.
- `Ambrosia/Database/SemanticSearchEngine.swift` and
  `Ambrosia/Database/VectorStore.swift`: embedding initialization and vector
  matrix loading/copying.
- `Ambrosia/Database/DatabaseMaintenanceCoordinator.swift`: process activity
  assertion held during database maintenance.

If stack samples do not clearly line up with an action, add temporary
`OSSignposter` intervals around these operations and repeat the same capture.
Use interval names and small numeric metadata only; do not put book text, paths,
or other private content in signposts. Ambrosia’s existing launch signposts
provide a pattern in `Ambrosia/Utilities/LaunchSignposts.swift`.

## Reading a background-process result

“Background” can mean another app is frontmost while Ambrosia remains open; it
does not necessarily mean macOS has suspended Ambrosia. First verify whether
Ambrosia is still doing work in Time Profiler. Check the `DatabaseMaintenance`
activity state if a long maintenance task is active. If Ambrosia’s CPU is low
but a WebKit process remains busy, correlate that process with open reader
windows and Email-pane selection. If both are quiet but memory stays high,
investigate retained objects and loaded indexes separately from CPU.

For background source scans, prefer the Thread Performance Checker and Swift
Concurrency instruments where available. The Thread Performance Checker is
useful for priority inversions and blocking work, but use **Product → Profile**
for less instrumented performance measurements; see [Apple’s performance
diagnostics guidance](https://developer.apple.com/documentation/xcode/diagnosing-performance-issues-early?language=objc).
