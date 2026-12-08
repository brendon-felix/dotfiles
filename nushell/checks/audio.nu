# Run with: nu -n nushell/checks/audio.nu <mp3-path-or-url> <different-mp3-path-or-url>
use std/assert
use ../modules/audio.nu *

def main [first: string, second: string] {
    try {
        audio mp3 $first $second
        assert equal (job list | where description == 'audio player (mpv)' | length) 1
        audio pause
        assert (audio status).paused
        assert equal ((audio status).playlist | length) 2

        audio prev
        assert (audio status).playlist.0.current
        audio next
        assert (audio status).playlist.1.current
        audio next
        assert (audio status).playlist.1.current
        audio prev
        assert (audio status).playlist.0.current
        assert (audio status).paused

        assert equal (audio volume 17) 17.0
        audio play
        assert (not (audio status).paused)
        audio play $second --gain -60
        assert equal (audio volume) 10.0
        assert equal ((audio status).playlist | length) 1
        audio stop
        assert equal (job list | where description == 'audio player (mpv)' | length) 0

        # Restart after stop, and ensure each tone replaces the previous source.
        audio sine-wave 500 2sec --gain -45
        assert ((audio status).playlist.0.filename | str contains 'sin')
        assert equal (audio status).mode bench
        assert equal (audio status).output.software_volume 100.0
        assert equal (audio volume 5) 5.0
        assert equal (audio status).output.software_volume 100.0
        assert equal (audio status).signal.level (-45.0)
        audio square-wave 500 2sec
        assert ((audio status).playlist.0.filename | str contains 'sgn')
        audio triangle-wave 500 2sec
        assert ((audio status).playlist.0.filename | str contains 'asin')
        audio calibrate loopback 0.025 | ignore
        audio tone 1000 2sec --channel left --profile loopback --volts 0.05
        assert ((((audio status).signal.level - (-23.9794000867)) | math abs) < 0.000001)
        audio play $first
        assert equal (audio status).mode music
        assert equal (audio status).output.software_volume 5.0
        audio tone 440 --level -60
        sleep 3250ms
        let tone = (audio status)
        assert equal $tone.signal.duration_seconds null
        assert (not $tone.idle) 'The durationless tone stopped.'
        audio sweep 200 4000 --steps 3 --dwell 100ms --level -60
        sleep 900ms
        let sweep = (audio status)
        assert equal $sweep.signal.duration_seconds null
        assert (not $sweep.idle) 'The durationless sweep stopped.'
        audio stop
        assert equal (job list | where description == 'audio player (mpv)' | length) 0
    } catch {|err|
        audio stop
        $err.raw
    }
    print 'Audio background-job smoke test passed.'
}
