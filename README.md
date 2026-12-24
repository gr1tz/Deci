# Deci

A small menu bar volume mixer for Mac. Set the volume of each app separately, right from the menu bar.

<img src="docs/deci.png" width="310" alt="Deci's panel, showing the main volume, output and input devices, and a volume slider for each app">

## Features

- **Volume for each app**, with mute. Levels are remembered after you quit.
- **Main volume** for the whole Mac.
- **Output and input switching.**
- **Lower apps during calls.** Other apps drop to 30% of their normal volume. You can still change them during the call, and your normal volumes come back when it ends.
- **Open at login.**

Settings are in the **⋯** menu. Audio is processed on your Mac. Deci doesn't save or send any of it.

## Requirements

- macOS 15 or later
- A Mac with Apple silicon
- Xcode or its Command Line Tools, to build it

## Build

```bash
./build.sh
```

Then move `build/Deci.app` to your Applications folder and open it.

The first time you lower an app's volume, macOS asks for audio recording permission. Deci needs it to adjust that app's sound. If you miss the prompt, allow Deci in **System Settings → Privacy & Security → Screen & System Audio Recording**, then reopen it.

Builds are signed for local use only, so macOS may ask again after you rebuild. To use your own certificate, set `CODESIGN_IDENTITY`.

## Good to know

- Deci treats an app as being on a call when it uses a microphone and plays sound at the same time. Music-making apps can trigger this too.
- For a call in a browser, other tabs in that browser aren't lowered.
- Sound from adjusted apps plays in stereo.
