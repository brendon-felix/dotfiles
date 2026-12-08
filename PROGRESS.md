# Progress: bench audio commands

## Goal
Add repeatable bench signals, channel/polarity controls, calibration, capture, measurements, and useful output status to the existing background audio module. Test on fermi and Turing; don't disturb Turing's main checkout.

## Done
- [x] Existing background playback and song controls are on `hey/nushell-audio` at `592a800`.
- [x] Added channel/polarity, independent dBFS, sweeps/noise/bursts/two-tone, session calibration, and active output status. Signal graphs, player state, and UM2 playback passed on fermi.
- [x] Added WAV capture and file analysis. Synthetic measurement fixtures and ALSA null capture passed; no analog loopback was assumed.
- [x] Tested Unix capture cancellation on fermi and ran all three audio checks on fermi and Turing. Verified UM2 ALSA PCM status and Turing's CoreAudio output resolution.

## Next
- Physical analog loopback remains unverified. Native Windows playback and capture are not implemented after the Nushell-only migration.

## Decisions
- Keep 48 kHz stereo signal generation and the fail-closed UM2 route on fermi.
- Calibration is tied to the measured sine frequency, channel, physical knob, and load. Capture defaults to the UM2 on fermi and does not assume an analog loopback is plugged in.
- Turing tests use `~/Projects/dotfiles-audio`, not its dirty original checkout.
