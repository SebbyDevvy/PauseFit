# PauseFit

Make spoken audio longer or shorter by changing only its pauses.

PauseFit turns a 10-minute guided meditation into a 9- or 15-minute one. The voice is never cut, sped up or slowed down. It works on recordings with real pauses in them, such as meditations, breathing exercises, language lessons and slow talks.

```
$ pausefit talk.wav
Length     10:17
Can be     8:24 to 16:00
Pauses     39 that can change
Try        --minutes 15

$ pausefit talk.wav --minutes 15
10:17 → 15:00  /Users/me/talk 15 min.m4a
```

It's a Swift package and a command-line tool, with no dependencies.

## How it works

1. **Find the pauses.** It measures the level every 10 ms and picks a threshold that suits the recording, so it handles both clean studio silence and a quiet room.
2. **Plan the length.** Pauses of 1.5 seconds or more share the change. When shrinking, each keeps at least 1.5 seconds. When growing, each gets up to 3 times as long, and at most 2 minutes longer. The total is right to the frame.
3. **Write the file.** Speech is copied as it is. Longer pauses are filled with the room's own sound, taken from the same pause, so the background doesn't drop out. Cuts get a 20 ms crossfade.

Changes happen in the middle of a pause, away from the words on both sides. Silence at the start and end stays the same.

## Command line

You need a Mac with Swift 6.

```bash
git clone https://github.com/SebbyDevvy/PauseFit
cd PauseFit
swift run -c release pausefit ~/Desktop/talk.m4a --minutes 15
```

| Option | Does |
|---|---|
| `--minutes`, `--seconds` | The length you want. Leave it out to see which lengths are possible |
| `-o`, `--output` | Where to save it, as wav, aiff, caf or m4a |
| `--closest` | Uses the closest length when yours can't be reached |
| `--force` | Replaces the output if it exists. The recording itself is never replaced |

## In your app

```swift
.package(url: "https://github.com/SebbyDevvy/PauseFit", branch: "main")
```

```swift
import PauseFit

let map = try SilenceAnalyzer.analyze(fileAt: recording)
let plan = TimelinePlanner.plan(map, length: .target(.seconds(15 * 60)))
try PauseFitExporter.export(plan, pauseMap: map, from: recording, to: output)
```

Both the analysis and the export read the whole file, so call them off the main actor.

- `LengthOptions.suggest(for: LengthRange(map))` gives up to four lengths to offer as buttons.
- `plan.wasClamped` is true when the length couldn't be reached and the closest one was used.
- `PauseMap` is `Codable`, so you can analyze a recording once and keep the result.
- To play without writing a file, schedule each of `plan.segments` on an `AVAudioPlayerNode` at its `outputStart`. The added pauses are then silent.

## Try the demo

Open `Demo/PauseFitDemo.xcodeproj` in Xcode 16 or later and press Run, on a Mac or in the iOS Simulator. Drag the slider and watch the pauses change while the words stay the same size, then play both versions and compare. It starts with a sample made by your device's own voice, and you can choose a recording of your own.

The demo needs macOS 14 or iOS 17. To run it on your iPhone or iPad, choose your team under Signing & Capabilities.

## What it can't do

- Recordings with music or loud noise under the voice keep their length, because the pauses can't be told apart from the speech. Add the music afterwards.
- Fast talk without pauses of 1.5 seconds or more can't change either.
- A pause that grows a lot repeats the sound in it. A steady room is hard to notice, but a clock or a bird in the pause will come back.
- It can't tell a pause that matters from one that doesn't. They all change together.
- Export supports mono and stereo.

## Requirements

Swift 6. macOS 13, iOS 16 or visionOS 1, or later.

## License

[MIT](LICENSE)
