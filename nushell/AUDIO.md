# Audio bench commands

The commands are loaded by `nushell/modules/mod.nu`. The orchestration and tests are Nushell. On Linux and macOS, playback uses mpv and `socat` (a local Unix-socket transport); audio capture uses FFmpeg and `socat`. Playback uses one mpv background job per Nushell session. `audio pause`, `audio play` (without a source), `audio status`, and `audio stop` control that job. A bench signal replaces the music queue, and `audio volume` only changes music volume. A recording is a separate job.

## Generate signals

```nu
audio tone 1000 --channel left --level -30  # Runs until audio stop
audio tone 1000 5sec --invert right --fade 10ms
audio sweep 20 20000 10sec
audio sweep 100 10000 --steps 8 --dwell 500ms
audio sweep 10000 100 3sec --linear
audio noise pink 15sec --seed 42
audio burst 1000 --on 100ms --off 400ms --count 5
audio two-tone 1000 1200 5sec
```

Omit the duration to run a bench signal until `audio stop`. A sweep without a duration repeats every 10 seconds (or at the period specified by `--steps` and `--dwell`). A burst train can instead stop after `--count` pulses. Music still plays through its queue once; recordings remain time-limited.

All bench generators offer `--channel left|right|both`, `--invert left|right|both`, and `--level` as a peak dBFS preset (default −30). Tab completes the available levels: −60, −50, −40, −30, −24, −20, −18, −12, −6, −3, and 0. Use 0 only when you deliberately want full scale. Inversion does not turn on an unused channel. Fades are adjustable with `--fade`; for bursts they apply to each pulse. Noise and two-tone levels are peak ceilings, not RMS targets; each sine in a two-tone signal is 6.02 dB below the sum ceiling. Stereo noise uses the same samples in both channels unless one is muted or inverted.

The sources are rendered at 48 kHz. The square and triangle waves are not band-limited, so high-frequency harmonics can alias; use a sine for frequency response or distortion checks. The UM2 is an audio interface, not a DC or calibrated RF source. Start at a low level. On fermi, playback and default capture require the UM2 rather than falling back to another device. Elsewhere playback uses the system's default output. `audio status` shows the active backend, PCM sample rate and channel layout, and the requested signal routing. On macOS, `audio status --resolve-device` also looks up the current CoreAudio default output name.

## Calibrate a voltage

Play a reference sine and measure its RMS voltage at the actual load after the fade:

```nu
audio tone 1000 10sec --channel left --level -30
# Example only: replace 0.025 with the voltage you actually measured.
audio calibrate um2-left 0.025 --channel left --frequency 1000 --level -30
audio tone 1000 5sec --channel left --profile um2-left --volts 0.05
```

References are only kept in the current Nushell session and must match the sine frequency and single channel. The result is an estimate based on a linear gain change, not a voltage measurement. Recalibrate after changing the device, hardware output level, or load. Requests that would exceed 0 dBFS are rejected.

## Capture and measure

```nu
# With a line-level loopback already connected:
audio tone 1000 10sec --channel left --level -30
sleep 250ms                           # Skip the starting fade.
let capture = (audio record ./loopback.wav 5sec)
job list                              # Wait until the recording job has finished.
audio measure $capture.path
audio measure $capture.path --tone 1000
```

`audio record` writes a new 16-bit PCM WAV and won't overwrite an existing file. The completed file is published atomically, so the destination filesystem must support hard links. To choose an input use an ALSA PCM name on Linux or an AVFoundation audio index on macOS. File analysis uses FFmpeg and ffprobe. It does not need a player or capture device. macOS microphone permission may be required. Do not assume the input can take speaker-level voltages: use a compatible line-level input and keep phantom power off for loopback. Measure a direct loopback baseline before measuring the equipment under test.

Cancel an in-progress recording with `job kill $capture.id` to discard the incomplete WAV. Managed playback and capture are not available on Windows; `audio measure` only needs FFmpeg and ffprobe and does not use Unix sockets.

Measurements are per channel. Full-scale hits do not prove analog clipping, and clipped analog signals needn't hit digital full scale. `--tone` estimates the frequency and unweighted THD+N of a steady single tone; trim off fades, silence, and transients before analysis. This is not an analyzer-grade measurement.
