# Pure FFmpeg/lavfi graph builders for the 48 kHz bench signal path.

const levels = [-60 -50 -40 -30 -24 -20 -18 -12 -6 -3 0]

export def 'bench levels' [] { $levels }

export def 'bench preset' [level: number] {
    if $level not-in $levels {
        error make {msg: $"Choose a preset peak level in dBFS: ($levels | str join ', ')."}
    }
    $level | into float
}

export def 'bench seconds' [time: any] {
    if $time != null { ($time | into int) / 1_000_000_000 }
}

export def 'bench frequency' [hz: float] {
    if not ($hz > 0 and $hz < 24000) {
        error make {msg: 'Frequency must be above 0 Hz and below 24 kHz.'}
    }
    $hz
}

export def 'bench level' [dbfs: float] {
    if not ($dbfs >= -150 and $dbfs <= 0) {
        error make {msg: 'Peak level must be between -150 and 0 dBFS.'}
    }
    $dbfs
}

# Express times as whole microseconds so lavfi's duration parser never receives scientific notation.
def 'bench time' [seconds: float] { $"(($seconds * 1_000_000 | math round | into int))us" }

def 'bench duration option' [seconds: any] {
    if $seconds == null { '' } else { $":d=(bench time $seconds)" }
}

export def 'bench oscillator' [expr: string, seconds: any] {
    $"aevalsrc=exprs='($expr)':s=48000:c=mono(bench duration option $seconds)"
}

export def 'bench graph' [source: string, seconds: any, opts: record] {
    if $seconds != null and $seconds < (1 / 48000) {
        error make {msg: 'Length must be at least one sample (about 21 microseconds).'}
    }
    let channel = $opts.channel
    let invert = ($opts.invert | default 'none')
    if $channel not-in [left right both] or $invert not-in [none left right both] {
        error make {msg: 'Channel must be left, right or both; invert must be none, left, right or both.'}
    }
    let level = (bench level ($opts.level | into float))
    let fade = (bench seconds $opts.fade)
    if $fade < 0 { error make {msg: 'Fade cannot be negative.'} }
    let cycle = $opts.cycle_seconds?
    let segment = ($seconds | default $cycle)
    let edge = if $segment == null { $fade } else { [$fade ($segment / 2)] | math min }
    let left = if $channel == right { '0*c0' } else if $invert in [left both] { '-1*c0' } else { 'c0' }
    let right = if $channel == left { '0*c0' } else if $invert in [right both] { '-1*c0' } else { 'c0' }
    let fades = if $edge < (1 / 48000) { '' } else if $cycle != null {
        # Close each repeated sweep cleanly before jumping back to its start.
        $",aeval=exprs='val\(0\)*min\(1,min\(mod\(t,($cycle)\)/($edge),\(($cycle)-mod\(t,($cycle)\)\)/($edge)\)\)'"
    } else {
        let fade_in = $",afade=t=in:d=(bench time $edge)"
        if $seconds == null { $fade_in } else {
            $"($fade_in),afade=t=out:st=(bench time ($seconds - $edge)):d=(bench time $edge)"
        }
    }
    $"($source),volume=($level)dB($fades),pan=stereo|c0=($left)|c1=($right)"
}

export def 'bench sweep' [start: float, end: float, seconds: float, linear: bool, steps?: int] {
    if $start == $end { error make {msg: 'Sweep endpoints must differ.'} }
    if $steps != null and ($steps < 2 or $steps > 10000) {
        error make {msg: 'A stepped sweep needs 2–10000 steps.'}
    }
    let linear = $linear or ((($end - $start) | math abs) / $start < 0.00000001)
    if $steps == null {
        if $linear {
            let delta = $end - $start
            $"sin\(2*PI*\(($start)*t+($delta)*t*t/\(2*($seconds)\)\)\)"
        } else {
            let ratio = $end / $start
            $"sin\(2*PI*($start)*($seconds)/log\(($ratio)\)*\(exp\(log\(($ratio)\)*t/($seconds)\)-1\)\)"
        }
    } else {
        let dwell = $seconds / $steps
        if $dwell < (1 / 48000) { error make {msg: 'Each sweep step must last at least one sample.'} }
        let setup = $"st\(0,min\(floor\(t/($dwell)\),($steps - 1)\)\);st\(1,t-ld\(0\)*($dwell)\);"
        if $linear {
            let delta = ($end - $start) / ($steps - 1)
            $"($setup)sin\(2*PI*\(($dwell)*ld\(0\)*\(($start)+($delta)*\(ld\(0\)-1\)/2\)+\(($start)+($delta)*ld\(0\)\)*ld\(1\)\)\)"
        } else {
            let ratio = ($end / $start) ** (1.0 / ($steps - 1))
            $"($setup)st\(2,pow\(($ratio),ld\(0\)\)\);sin\(2*PI*($start)*\(($dwell)*\(ld\(2\)-1\)/\(($ratio)-1\)+ld\(2\)*ld\(1\)\)\)"
        }
    }
}

# Make the sweep's time variable local to each cycle without reopening the device.
export def 'bench repeat sweep' [expr: string, seconds: float] {
    let repeated = ($expr | str replace --all --regex '\bt\b' 'ld(3)')
    $"st\(3,mod\(t,($seconds)\)\);($repeated)"
}

export def 'bench burst' [frequency: float, on: float, off: float, fade: float] {
    let period = $on + $off
    let fade = ([$fade ($on / 2)] | math min)
    let pulse = 'sin(2*PI*' + ($frequency | into string) + '*ld(0))'
    let envelope = if $fade >= (1 / 48000) {
        $"max\(0,min\(1,min\(ld\(0\)/($fade),\(($on)-ld\(0\)\)/($fade)\)\)\)"
    } else { $"lt\(ld\(0\),($on)\)" }
    $"st\(0,mod\(t,($period)\)\);($pulse)*($envelope)"
}

export def 'bench noise' [color: string, seconds: any, seed: int] {
    if $color not-in [pink white] { error make {msg: 'Noise must be pink or white.'} }
    if $seed < -1 or $seed > 4294967295 { error make {msg: 'Seed must be -1 (random) or 0–4294967295.'} }
    $"anoisesrc=color=($color):r=48000:seed=($seed)(bench duration option $seconds),aeval=exprs='clip\(val\(0\),-1,1\)'"
}
