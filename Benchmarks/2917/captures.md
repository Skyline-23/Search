# Full-page capture responsiveness and memory

I compared [upstream](https://github.com/driceroland/Search/commit/92ae8dfb771c00b4b7eb3764d0001888b1a53f38) with [the downstream production code](https://github.com/Skyline-23/Search/commit/063f2813a3a9bbdced03e38523df97ec011e621d) on an M3 Pro Mac. The worst main-loop pass in a sequence of six captures fell from 217.90 ms to 14.70 ms at the median. The time to save the file fell much less. Each web view still had to produce the document. The app could handle other events while a worker drew the page and encoded the images.

The first experiment measures the hidden application as a whole. The second varies the TIFF writer independently to investigate the change in memory between captures.

## How much time does a full-page capture occupy the main loop?

I ran [the capture probe](../../Tests/perf_capture.py) on the two Release builds. Each process opened a hidden 1,280 × 820 window with the same local page, scrolled down and captured the full document six times. The test uses a temporary file and a private pasteboard. A separate pilot checked the harness. I alternated which build went first in each of [six fresh pairs](follow-up/capture-runs.csv). All 72 PNG files in those pairs measured 2,560 × 10,080 pixels and had the same SHA-256, `1154ebe6c080f218c842fde6339dfd729c91c9b19f49cd8dad30a52b64b4e065`.

| Per launch | Upstream | Fork |
| --- | ---: | ---: |
| Longest pass across six requests, ms | 217.90 | 14.70 |
| Time to first reply, ms | 321.00 | 279.90 |
| Time to later replies, ms | 209.05 | 193.45 |
| Time spent in run-loop passes, repeats, ms | 211.90 | 19.15 |
| Search CPU, repeats, ms | 226.30 | 208.25 |
| Footprint before the first request, MiB | 57.20 | 58.45 |
| Footprint after the first request, MiB | 256.60 | 256.70 |
| Footprint after the sixth request, MiB | 748.15 | 354.10 |
| Change from initial to final footprint, MiB | 690.85 | 295.60 |

Each cell is a median over six processes. For repeated requests I took the median of captures two through six in each process first. Each observation covers two seconds from the command. The reply includes the capture and save. Run-loop time and CPU include other work inside the same two seconds. The display was asleep at the start and end of each launch. The numbers do not measure visible frames. These measurements cover the Search process alone.

Every pair had a shorter worst pass and lower final footprint. Across the 36 requests per build, the number of run-loop passes above 50 ms was 36 upstream and zero on the fork. The fork used 393.9 to 394.4 MiB less at the last sample of each pair. The samples were taken at the ends of the two-second intervals, so they cannot establish a peak or prove a leak.

The [capture worker](../../Sources/Search/Features/Screenshots/CaptureRenderer.swift) serializes drawing, encoding and file writes. [The TIFF encoder](../../Sources/PageRendering/PageRaster.swift) reserves space for the pixels. The inspector only needs a PNG and skips the TIFF. Other parts of the builds differ too, including the test pasteboard. I did not attribute the whole saving to one change.

I separately exercised [the two encoders](follow-up/capture-formats.csv) with 10 synthetic inputs outside the app. I compared the PNG bytes from the app and inspector against their corresponding upstream methods. TIFF checks compare decoded premultiplied sRGB pixels and the image size in points, allowing a tenth of a point for metadata rounding. The table records digests of the normalized TIFF pixels. I included a document taller than 30,000 points, an offset media box, several scales, transparency and wide-gamut input. The normalized comparison does not check all metadata or colors outside sRGB.

## What does preallocating the TIFF buffer change?

The WebKit comparison changes many things. To isolate the buffer, I built the [fork's renderer](../../Sources/PageRendering/PageRaster.swift) separately with Swift 6 and `-Osize`. Four processes per method encoded one fixed bitmap six times on an actor. Each method ran once in each position. There was no WebKit, clipboard or file output. The input remained live. The PNG and TIFF output buffers went out of scope before each idle sample. I read physical footprint after 80 ms for captures one through five and after one second for capture six.

| Method | After one, MiB | After six, MiB | Paired change within process, MiB |
| --- | ---: | ---: | ---: |
| AppKit TIFF representation | 203.20 | 696.13 | +492.94 |
| ImageIO with zero initial capacity | 302.26 | 795.13 | +492.89 |
| ImageIO with space reserved, as shipped in the fork | 300.59 | 300.86 | +0.27 |
| PNG only, as used by the inspector | 103.16 | 103.37 | +0.20 |

These are medians from [16 fresh processes](follow-up/allocation-runs.csv). The two ImageIO builds differed by one expression. Replacing `width × height × 4 + 65,536` with zero kept the TIFF size at 103,229,326 bytes but increased the median final footprint by 494.3 MiB. This control reproduces the growth without a page, a window or another owner of the captures. It also exposes a cost. The first post-capture footprint with reserved space is higher than with the AppKit method.

Physical footprint includes allocator and system costs. The samples do not count retained images or establish the lifetime of unused allocations. The reserved-buffer control and the application run use different input paths. Their absolute numbers are not interchangeable.

## Repeating the comparison

For the application run, use two isolated local Release builds that include the test socket. Keep both separate from daily browsing. The [probe](../../Tests/perf_capture.py) expects an absolute path and refuses to reuse a running process or profile. Run it once per build per pair. Alternate the order for the next pair. Wait for each process to exit before starting the next one.

```sh
PERF_APP="$LOCAL_RELEASE/Search.app" python3 -B Tests/perf_capture.py
```

The probe sends `snap` as a nested `perftimed` command. Check the [upstream handler](https://github.com/driceroland/Search/blob/92ae8dfb771c00b4b7eb3764d0001888b1a53f38/Sources/Search/Bench.swift#L2242) and [downstream handler](../../Sources/Search/App/Automation/Bench.swift) for the timing boundaries. Compare each PNG digest, tab dimensions and crop status before using the timings.

For the allocation control, use `PageRaster.Source.snapshot` with the same 2,560 × 10,080 sRGB bitmap at 1,280 × 5,040 points. The three TIFF cases call `PageRaster.render`. Keep the existing code for the reserved case. For the growing case, use `NSMutableData(capacity: 0)`. For the AppKit case, use `rep.tiffRepresentation` directly. The fourth case calls `PageRaster.png`. Use a fresh process per case, serialize requests through a single actor and release each result before the idle sample. The inspector and app each own an actor in their own binary.
