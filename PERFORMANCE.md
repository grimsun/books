# Performance Verification

## Changes

- Home keeps its small set of sections mounted with stable heights. It does not
  recycle entire variable-height sections while scrolling.
- Search and Library use native List row reuse and a shared book-card component.
- Home selections and feed data survive tab changes and navigation. Unchanged
  library revisions and search queries do not trigger reloads or list replacement.
- Detail screens begin with the selected Book, then refresh saved state and metadata.
- Image I/O downsampling, decompression, file access, JSON decoding, and library
  transactions run on worker actors/tasks instead of the UI actor.
- All surfaces share decoded cover bitmaps. Visible cache hits render immediately.
  Smaller cards reuse a suitable larger bitmap instead of decoding another copy.
- Cache budgets are 24 MiB decoded images, 4 MiB compressed images, and 128 MiB
  HTTP disk storage with no additional HTTP memory cache. NSCache responds to
  memory pressure, and the app explicitly clears decoded cache on memory warnings.
- Shared image requests are coalesced and cancelled when their last reader leaves.
- Five bundled seed covers make initial Home independent of network latency.
- `LibraryStore` loads the library once and patches it in place after each write.
  Saving a book or updating progress does not reload the library on any screen,
  saving does not re-fetch book metadata, and opening a book looks up its saved
  state by ID instead of fetching the whole library.

## Measurements

iPhone 17 Pro Simulator, iOS 26.2, Xcode 27.2. Three iterations of four Home swipes
after warming the feed. Decimal MB below are derived from XCTest's kB metrics.

| Configuration | Peak Physical Memory | App CPU Time Per Swipe Sequence |
| --- | ---: | ---: |
| Original Debug baseline | 82.96 MB | 1.083 s |
| Optimized Debug | 72.25 MB | 1.303 s |
| Optimized Release | 70.66 MB | 1.200 s |

The memory reduction is measurable. Warm-scroll CPU did not improve; do not infer
an FPS improvement from these results or compare different configurations as if
they were the same benchmark. Stable anchors and removal of blocking work address
layout jumps and responsiveness separately from aggregate CPU usage.

Release launch-to-responsive-first-frame averaged 1.58 s with clean app data.
These are process launches under XCTest, not OS/filesystem-cache-cold launches.

### LibraryStore refactor

Same session, same simulator, Debug, before (`5e2ea0d`) and after the refactor.

| Benchmark | Before | After |
| --- | ---: | ---: |
| Home scroll peak memory | 71,547 kB | 71,699 kB |
| Home scroll CPU time | 1.275 s | 1.293 s |
| 1,000-book Library peak memory | 82,229 kB | 80,541 kB |
| 1,000-book Library CPU time | 1.478 s | 1.475 s |
| Clean launch to responsive | 1.571 s | 1.600 s |

Scrolling and launch are unchanged within noise. These benchmarks do not save
books or update progress, so they do not show the removed library reloads; the
`libraryStoreLoadsOnceAndAppliesWritesWithoutRefetching` core test verifies that
writes never trigger another fetch.

Checks include 21 core tests, a real Open Library search/detail/save, shared image
cache/cancellation tests, a 1,000-book Library stress test, retained tab positions,
repeated Home scrolling, push/pop restoration, and zero attempted network requests
for the seeded Home feed. Anchor checks compare position and dimensions within
two points instead of merely verifying that content exists.

Animation Hitches is unsupported on this simulator. A short Time Profiler trace
was captured, but simulator CPU/anchor checks do not certify physical-device frame
pacing or 60/120 FPS. Profile a Release build on an iPhone for that assessment.

### December pass: recommendations, server and device tiles

Changes:

- Open Library requests stay spaced one second apart (Open Library's guidance), but a request
  the reader is waiting on (search, a book's page) now takes the next slot ahead of background
  recommendation searches.
- Recommendation searches are issued together and merged in seed order, so the ranking does
  not depend on response order. Under the one-second spacing this saves only the overlap of
  response time; it matters when a response takes longer than a second.
- The last live recommendations are kept on disk, so a relaunch shows them instead of the sample
  shelf while the refresh runs. Home still asks for picks each time it appears, but an unchanged
  result no longer replaces the shelf, so it doesn't redraw or reload covers.
- Server, device and library grid tiles shadow a plain rounded rectangle behind the cover
  (`coverTileShadow()`) instead of the clipped image, and the format badge uses a plain fill
  instead of a material, so tiles don't need an offscreen pass or a blur each.
- The server grid knows which books are downloaded from one folder listing, kept up to date on
  download and removal, instead of two `fileExists` calls per tile per redraw.

Live Open Library, macOS, `LivePerformanceTests` (seven seeds: two authors, three genres, two
books being read; a search typed 0.5 s after the recommendations start):

| | Before | After |
| --- | ---: | ---: |
| Recommendations ready | 7.41 s, 7.44 s | 7.60 s, 7.60 s, 7.73 s |
| Search typed during the load | 0.91 s, 5.87 s | 0.74 s, 0.62 s, 0.83 s |

Before, the search waited for whichever throttled request woke first, anywhere from one slot
to nearly all seven. Recommendations take slightly longer now because the search goes first.

iPad Pro 13-inch (M5) Simulator, iOS 26.2, Xcode 27.3, Debug, same simulator, before
(`85698ce`) and after, three iterations each:

| Benchmark | Before | After |
| --- | ---: | ---: |
| Home scroll duration | 1.144 s | 1.105 s |
| Home scroll peak memory | 71,847 kB | 71,241 kB |
| Home scroll CPU time | 0.884 s | 0.808 s |
| 1,000-book Library grid peak memory | 95,587 kB | 94,670 kB |
| 1,000-book Library grid CPU time | 1.891 s | 1.829 s |
| Clean launch to responsive | 1.996 s | 1.941 s |
| Warm relaunch to responsive | 2.035 s | 2.059 s |

These are within run-to-run noise. Offscreen shadow passes and material blurs are paid in the
system render server, not in the app's process, so these app CPU and memory metrics can't show
the tile changes; check them with Instruments' Core Animation tools on a device.

Checked and left alone: reader settings apply once per stepper tap and the progress slider
jumps only on release, so neither needs debouncing; annotation and device-library saves write
small JSON files only on edits.

## Reproducing

```sh
BOOKFLOW_LIVE_TESTS=1 swift test --package-path ios
BOOKFLOW_LIVE_TESTS=1 swift test --package-path ios --filter LivePerformanceTests
xcodebuild -project ios/BookFlowApp/BookFlowApp.xcodeproj \
  -scheme BookFlowApp -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

UI tests use a separate data store. The large-library fixture is enabled only in
Debug test launches. Launch metrics also run in Release; reset flags do not delete
the normal app's data in that configuration. XCTest results contain the individual
launch, CPU, memory, and scroll-duration measurements. Scroll duration is not FPS.
