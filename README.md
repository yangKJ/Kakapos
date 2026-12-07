# Kakapos

<img width=230px src="https://raw.githubusercontent.com/yangKJ/Kakapos/master/Screenshot/1.png" />

Kakapos is a Swift media engine for Apple platforms. Use it to capture and record camera footage, preview processed video, compose a timeline, or export a finished file. A recording can become a preview source, a timeline clip, or an export input through the same media contracts.

Kakapos manages media timing, frame delivery, capture sessions, and file writing. Your app supplies any per-frame effects through `FrameProcessor`. The example app shows how to use [Harbeth](https://github.com/yangKJ/Harbeth) as the rendering backend. Kakapos ships without an external SwiftPM dependency.

## Choose a workflow

| I want to… | Start with | What it gives me |
| --- | --- | --- |
| Preview a video with per-frame processing | `KakaposSurface.preview(player:)`, `PreviewPipeline` | Player frames routed through optional processors to a preview callback. |
| Capture and record camera footage | `CameraEngine`, `RecordingPipeline` | A shared capture session, processed preview, device controls, and a reusable `RecordedClip`. |
| Export an asset to a file | `ReaderWriterExportJob`, `VideoExportProfile` | Time-range export, optional frame processing, and explicit video, audio, and color settings. Use `VideoX` for the instruction-based export API. |
| Assemble clips, images, and audio | `TimelineComposition`, `TimelinePipeline` | Timeline layers, transitions, keyframes, and a compiled edit that can drive preview and export. |

`KakaposSurface` groups the umbrella API into Preview, Record, Export, and Timeline. For a smaller integration, link the SwiftPM product that owns your workflow.

## Installation

### Swift Package Manager

Add `https://github.com/yangKJ/Kakapos.git` in Xcode or in your package manifest. The examples below describe the current default branch. Pin a revision from that branch when you need these APIs in a reproducible build.

```swift
.package(url: "https://github.com/yangKJ/Kakapos.git", branch: "master")
```

| Product | Responsibility |
| --- | --- |
| `Kakapos` | Umbrella module and `KakaposSurface`. |
| `KakaposMediaCore` | Frames, metadata, sources, processors, sinks, and shared pipeline behavior. |
| `KakaposVideo` | Asset and player sources, processed preview, and offline export. |
| `KakaposCamera` | Camera capture, device controls, preview, and recording. |
| `KakaposTimeline` | Timeline composition, compilation, preview, and export. |

The current [package manifest](Package.swift) uses the Swift 6 toolchain and language mode. It declares iOS 13, macOS 12, tvOS 12, and watchOS 5 as package minimums. Individual APIs have their own platform and OS requirements. Camera capture is intended for supported iPhone and iPad hardware. Camera and microphone permissions, codec support, and advanced capture outputs depend on the host and device.

### CocoaPods

```ruby
pod 'Kakapos'
```

The [podspec](Kakapos.podspec) declares iOS 13 and macOS 12 and resolves tagged source. Check the installed tag for API availability before using examples from the default branch.

## Quick start

### Preview player frames

Create an `AVPlayer` in your app, keep the returned pipeline alive with your view or controller, then start both the pipeline and playback. This preview API is available on iOS and macOS.

```swift
import AVFoundation
import Kakapos

func startPreview(of url: URL) -> (player: AVPlayer, preview: PreviewPipeline) {
    let player = AVPlayer(url: url)
    let preview = KakaposSurface.preview(player: player) { image, metadata in
        // 在默认的主队列回调中呈现图像。
    }
    preview.start()
    player.play()
    return (player, preview)
}
```

Pass `processors:` to apply your app's frame processors before the callback. Call `preview.stop()` and pause the player when the host closes the preview.

### Export a local asset

Use a distinct output URL with an `.mp4` extension and keep the job so the host can cancel it if needed.

```swift
import AVFoundation
import Kakapos

func startExport(from inputURL: URL, to outputURL: URL) -> ReaderWriterExportJob {
    let job = ReaderWriterExportJob(
        asset: AVURLAsset(url: inputURL),
        outputURL: outputURL,
        exportProfile: VideoExportProfile(videoCodec: .h264, colorPolicy: .standardBT709)
    )
    job.export { result in
        switch result {
        case .success(let url):
            print("Exported:", url)
        case .failure(let error):
            print("Export failed:", error)
        }
    }
    return job
}
```

## Integration details

- **Frame delivery.** A `MediaSource` provides a `MediaFrame` and its timing metadata, a processor chain applies optional per-frame work, and a `MediaSink` delivers or writes the result. Processed preview favors the latest frame. Recording uses bounded real-time delivery, while offline pipelines can use lossless delivery.
- **Recording handoff.** `CameraEngine` manages the session when preview and recording share a camera. A completed `RecordedClip` can feed preview, timeline, or export. Its recording cadence summary is based on samples accepted by the writer.
- **Timeline compilation.** A compiled timeline carries the composition, video instructions, audio mix, and diagnostics. Check `isValid` before presenting the compiled edit. Reuse the compiled edit for preview and export when both should reflect the same edit.
- **HDR delivery.** On supported devices, camera capture can request HLG. Offline export profiles can request HLG or PQ with HEVC Main10. Custom HDR processors must support the requested dynamic range and return real 10-bit buffers. The CGImage preview callback delivers SDR images.

See the [example app](KakaposExamples), [Harbeth adapter](KakaposExamples/Views/HarbethExampleFrameProcessor.swift), and [HDR validation Lab](KakaposExamples/Views/HDRContractLabView.swift) for concrete integrations.

## Verify a change

Run `swift build` and `swift test` on macOS from the repository root. Open `Kakapos.xcodeproj` and run the `KakaposExamples` scheme to try the workflows. Verify camera permissions, interruptions, orientation, audio sync, and HDR playback on the target hardware.

[Shells](Shells) contains standalone FFmpeg and FFprobe utilities for media preparation and inspection. These are development tools outside the Swift library targets.

## License and support

Kakapos is available under the [MIT license](LICENSE). For questions and reproducible bug reports, use [GitHub Issues](https://github.com/yangKJ/Kakapos/issues). You can support the project through [GitHub Sponsors](https://github.com/sponsors/yangKJ) or [Buy Me a Coffee](https://www.buymeacoffee.com/yangkj3102).
