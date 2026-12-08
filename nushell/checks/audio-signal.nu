# Digital verification: this never opens an audio output or capture device.
use std/assert
use ../modules/audio-signal.nu *

const epsilon = 0.000001

# Stereo s32le has eight bytes per frame and enough precision for the level checks.
def render [source: string, seconds: any, opts: record, frames: int] {
    let graph = (bench graph $source $seconds $opts)
    # Bound the test output even when the graph has no end.
    let result = (^ffmpeg -v error -nostdin -f lavfi -i $graph -t 0.4 -c:a pcm_s32le -f s32le pipe:1 | complete)
    if $result.exit_code != 0 {
        error make {msg: $"FFmpeg render failed: ($result.stderr)"}
    }
    let pcm = ($result.stdout | into binary)
    assert equal ($pcm | bytes length) ($frames * 8)
    $pcm
}

def samples [pcm: binary, channel: range] {
    $pcm | chunks 8 | each {|frame|
        ($frame | bytes at $channel | into int --endian little --signed) / 2147483648
    }
}

def peak [samples: list<float>] {
    $samples | math abs | math max
}

def rms [samples: list<float>] {
    $samples | each {|x| $x * $x } | math avg | math sqrt
}

def crossings [samples: list<float>] {
    $samples | window 2 | where {|pair| $pair.0 <= 0 and $pair.1 > 0 } | length
}

def main [] {
    let opts = {channel: left, invert: null, level: -30, fade: 0sec}
    let sine = (bench oscillator 'sin(2*PI*1000*t)' 0.2)
    let left = (render $sine 0.2 $opts 9600)
    let left_samples = (samples $left 0..<4)
    let left_peak = (peak $left_samples)
    assert equal (peak (samples $left 4..<8)) 0.0
    assert ((($left_peak - (10 ** (-30.0 / 20))) | math abs) < $epsilon)
    assert ((((rms $left_samples) - ($left_peak / (2 | math sqrt))) | math abs) < $epsilon)

    let right = (render $sine 0.2 ($opts | merge {channel: right}) 9600)
    assert equal (peak (samples $right 0..<4)) 0.0
    assert equal (samples $right 4..<8) $left_samples

    let stereo = (render $sine 0.2 ($opts | merge {channel: both, invert: right}) 9600)
    let stereo_left = (samples $stereo 0..<4)
    assert equal $stereo_left $left_samples
    let sums = ($stereo_left | zip (samples $stereo 4..<8) | each {|pair| $pair.0 + $pair.1 })
    assert ((peak $sums) < $epsilon)

    for expr in [(bench sweep 200.0 4000.0 0.2 false) (bench sweep 200.0 4000.0 0.2 true)
        (bench sweep 200.0 4000.0 0.2 false 4) (bench sweep 200.0 4000.0 0.2 true 4)] {
        let sweep = (samples (render (bench oscillator $expr 0.2) 0.2 $opts 9600) 0..<4)
        assert ((crossings ($sweep | last 1200)) > ((crossings ($sweep | first 1200)) * 2))
    }
    let cycle = 0.2
    let repeated = (bench repeat sweep (bench sweep 200.0 4000.0 $cycle false 4) $cycle)
    let sweep = (render (bench oscillator $repeated null) null ($opts | merge {cycle_seconds: $cycle, fade: 10ms}) 19200)
    let repeated_samples = (samples $sweep 0..<4)
    let differences = ($repeated_samples | first 9600 | zip ($repeated_samples | last 9600) | each {|pair| $pair.0 - $pair.1 })
    assert ((peak $differences) < $epsilon)
    render (bench noise white null 123) null $opts 19200 | ignore

    let burst = (samples (render (bench oscillator (bench burst 1000.0 0.025 0.05 0.005) 0.1) 0.1 $opts 4800) 0..<4)
    assert ((peak $burst) > 0.02)
    assert equal (peak ($burst | slice 1440..<3360)) 0.0
    let two = (render (bench oscillator '(sin(2*PI*1000*t)+sin(2*PI*1400*t))/2' 0.2) 0.2 $opts 9600)
    assert ((peak (samples $two 0..<4)) <= ($left_peak + $epsilon))
    for color in [pink white] {
        let source = (bench noise $color 0.2 123)
        let pcm = (render $source 0.2 $opts 9600)
        let noise = (samples $pcm 0..<4)
        assert ((rms $noise) > 0.0)
        assert ((peak $noise) <= ($left_peak + $epsilon))
        assert equal ($pcm | hash sha256) (render $source 0.2 $opts 9600 | hash sha256)
    }
    print 'Bench signal graphs, levels, and channel routing passed.'
}
