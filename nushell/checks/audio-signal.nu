# Digital verification: this never opens an audio output or capture device.
use std/assert
use ../modules/audio-signal.nu *

const stats = '
import array, json, math, sys

samples = array.array("d", sys.stdin.buffer.read())
if sys.byteorder != "little": samples.byteswap()
left, right = samples[::2], samples[1::2]
if not left or len(left) != len(right):
    raise SystemExit("No stereo PCM rendered")

def peak(xs): return max(map(abs, xs))
def crossings(xs): return sum(a <= 0 < b for a, b in zip(xs, xs[1:]))

print(json.dumps(dict(frames=len(left), left_peak=peak(left), right_peak=peak(right),
    polarity_error=peak([a+b for a,b in zip(left,right)]),
    left_rms=math.sqrt(sum(x*x for x in left)/len(left)),
    gap_peak=peak(left[1440:3360]) if len(left) >= 3360 else None,
    crossings_start=crossings(left[:1200]), crossings_end=crossings(left[-1200:]),
    cycle_error=peak([a-b for a,b in zip(left[:9600],left[9600:19200])]) if len(left) >= 19200 else None)))
'

def render [source: string, seconds: any, opts: record] {
    let graph = (bench graph $source $seconds $opts)
    # Bound the test output even when the graph has no end.
    ^ffmpeg -v error -f lavfi -i $graph -t 0.4 -c:a pcm_f64le -f f64le pipe:1 | ^python3 -c $stats | from json
}

def main [] {
    let opts = {channel: left, invert: null, level: -30, fade: 0sec}
    let sine = (bench oscillator 'sin(2*PI*1000*t)' 0.2)
    let left = (render $sine 0.2 $opts)
    assert equal $left.frames 9600
    assert equal $left.right_peak 0.0
    assert ((($left.left_peak - (10 ** (-30.0 / 20))) | math abs) < 0.000001)
    assert ((($left.left_rms - ($left.left_peak / (2 | math sqrt))) | math abs) < 0.000001)
    let stereo = (render $sine 0.2 ($opts | merge {channel: both, invert: right}))
    assert ($stereo.polarity_error < 0.000001)

    for expr in [(bench sweep 200.0 4000.0 0.2 false) (bench sweep 200.0 4000.0 0.2 true)
        (bench sweep 200.0 4000.0 0.2 false 4) (bench sweep 200.0 4000.0 0.2 true 4)] {
        let sweep = (render (bench oscillator $expr 0.2) 0.2 $opts)
        assert ($sweep.crossings_end > ($sweep.crossings_start * 2))
    }
    let cycle = 0.2
    let repeated = (bench repeat sweep (bench sweep 200.0 4000.0 $cycle false 4) $cycle)
    let sweep = (render (bench oscillator $repeated null) null ($opts | merge {cycle_seconds: $cycle, fade: 10ms}))
    assert equal $sweep.frames 19200
    assert ($sweep.cycle_error < 0.000001)
    let continuous = (render (bench noise white null 123) null $opts)
    assert equal $continuous.frames 19200

    let burst = (render (bench oscillator (bench burst 1000.0 0.025 0.05 0.005) 0.1) 0.1 $opts)
    assert ($burst.left_peak > 0.02)
    assert equal $burst.gap_peak 0.0
    let two = (render (bench oscillator '(sin(2*PI*1000*t)+sin(2*PI*1400*t))/2' 0.2) 0.2 $opts)
    assert ($two.left_peak <= ($left.left_peak + 0.000001))
    for color in [pink white] {
        let noise = (render (bench noise $color 0.2 123) 0.2 $opts)
        assert ($noise.left_rms > 0.0)
        assert ($noise.left_peak <= ($left.left_peak + 0.000001))
        assert equal $noise (render (bench noise $color 0.2 123) 0.2 $opts)
    }
    print 'Bench signal graphs, levels, and channel routing passed.'
}
