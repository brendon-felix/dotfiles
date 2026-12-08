# Run with: nu -n nushell/checks/audio-measure.nu
use std/assert
use ../modules/audio-measure.nu *

def near [actual: float, expected: float, tolerance: float] {
    assert ((($actual - $expected) | math abs) <= $tolerance) $"Expected ($expected) ± ($tolerance), got ($actual)."
}

def fixture [path: string, signal: string, codec: string = pcm_s16le] {
    ^ffmpeg -v error -nostdin -n -f lavfi -i $signal -c:a $codec $path
}

def main [] {
    let dir = (mktemp -d)
    try {
        let stereo = ($dir | path join 'stereo.wav')
        fixture $stereo 'aevalsrc=0.5*sin(2*PI*997*t)|0.25*sin(2*PI*997*t):s=48000:d=1:c=stereo'
        let channels = (audio measure $stereo)
        assert equal ($channels | get channel) [1 2]
        assert equal ($channels | get samples) [48000 48000]
        assert equal ($channels | get full_scale_samples) [0 0]
        near $channels.0.rms_dbfs (-9.0309) 0.002
        near $channels.0.peak_dbfs (-6.0206) 0.002
        near $channels.1.rms_dbfs (-15.0515) 0.002
        near $channels.1.peak_dbfs (-12.0412) 0.002

        let limits = ($dir | path join 'limits.wav')
        # Three frames per channel: exact rails, followed by one LSB quieter.
        fixture $limits 'aevalsrc=if(eq(n\,0)\,32767/32768\,32766/32768)|if(eq(n\,0)\,-1\,-32767/32768):s=48000:d=0.0000625:c=stereo'
        let rails = (audio measure $limits)
        assert equal ($rails | get samples) [3 3]
        assert equal ($rails | get full_scale_samples) [1 1]
        near $rails.1.peak_dbfs 0.0 0.000001
        assert (try { audio record $limits | ignore; false } catch {|err| $err.msg | str contains 'Refusing to overwrite' })
        assert equal (audio measure $limits) $rails

        let both = ($dir | path join 'both.wav')
        fixture $both 'aevalsrc=if(eq(mod(n\,3)\,0)\,8388607/8388608\,if(eq(mod(n\,3)\,1)\,-1\,8388606/8388608)):s=48000:d=0.1' pcm_s24le
        assert equal (audio measure $both | first | get full_scale_samples) 3200

        let over = ($dir | path join 'over.wav')
        fixture $over 'aevalsrc=1.25:s=48000:d=0.1' pcm_f32le
        let over_result = (audio measure $over --tone 997 | first)
        assert equal $over_result.full_scale_samples 4800
        near $over_result.peak_dbfs 1.9382 0.00001
        assert equal $over_result.fundamental_hz null
        assert equal $over_result.thdn_db null

        let silence = ($dir | path join 'silence.wav')
        fixture $silence 'anullsrc=r=48000:cl=mono:d=0.25'
        let quiet = (audio measure $silence --tone 997 | first)
        assert equal $quiet.rms_dbfs null
        assert equal $quiet.peak_dbfs null
        assert equal $quiet.full_scale_samples 0
        assert equal $quiet.fundamental_hz null
        assert equal $quiet.thdn_db null

        let harmonic = ($dir | path join 'harmonic.wav')
        # Offset from the expected frequency and a DC offset; the harmonic is -40 dBc.
        fixture $harmonic 'aevalsrc=0.03125+0.5*sin(2*PI*997.2*t)+0.005*sin(4*PI*997.2*t)|0.5*cos(2*PI*996.6*t)+0.01*sin(4*PI*996.6*t):s=48000:d=1:c=stereo' pcm_f32le
        let fit = (audio measure $harmonic --tone 997)
        near $fit.0.fundamental_hz 997.2 0.005
        near $fit.0.thdn_db (-40.0) 0.04
        near $fit.1.fundamental_hz 996.6 0.005
        near $fit.1.thdn_db (-33.9794) 0.04
        let wrong = (audio measure $harmonic --tone 1800 | first)
        assert equal $wrong.fundamental_hz null
        assert equal $wrong.thdn_db null
    } catch {|err|
        rm --recursive --force $dir
        error make {msg: $err.msg}
    }
    rm --recursive --force $dir
    print 'Audio measurement fixture checks passed.'
}
