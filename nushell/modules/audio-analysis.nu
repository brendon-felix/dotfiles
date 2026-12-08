# FFmpeg handles sample-rate work; Nushell parses cumulative filter stats and fits the tone.
const tau = 6.283185307179586
const moment_scale = 1000000

def 'analysis require' [command: string] {
    if (which $command | where type == external | is-empty) {
        error make {msg: $"Install ($command) and put it on PATH."}
    }
}

def 'analysis stats' [path: string, source: string, branches: record] {
    let names = ($branches | columns)
    let inputs = ($names | each {|name| $"[in_($name)]" } | str join)
    let filters = ($branches | items {|name, filter| $"[in_($name)]($filter)[out_($name)]" } | str join ';')
    let graph = $"[0:a:0]($source)asplit=($names | length)($inputs);($filters)"
    let mapping = ($names | each {|name| [-map $"[out_($name)]"] } | flatten)
    let run = (^ffmpeg -hide_banner -nostdin -nostats -v info -xerror -protocol_whitelist file -i $path -filter_complex_threads 1 -filter_complex $graph ...$mapping -c:a pcm_f64le -f null - | complete)
    if $run.exit_code != 0 {
        error make {msg: $"FFmpeg analysis failed: ($run.stderr | lines | last 8 | str join (char nl))"}
    }
    let lines = ($run.stderr | lines | parse -r '^\[astats@(?<tag>\w+) @ [^\]]+\] (?<key>[^:]+)(?:: (?<value>\S+))?$')
    mut channel = 'overall'
    mut stats = {}
    for row in $lines {
        match $row.key {
            'Channel' => { $channel = $row.value }
            'Overall' => { $channel = 'overall' }
            _ => { $stats = ($stats | upsert $"($row.tag)/($channel)/($row.key)" $row.value) }
        }
    }
    $stats
}

def 'analysis number' [stats: record, tag: string, channel: any, field: string] {
    let value = ($stats | get --optional $"($tag)/($channel)/($field)")
    if $value == null or $value in ['inf' '-inf' 'nan' '-nan'] { null } else { $value | into float }
}

def 'analysis detector' [channels: int, depth: int] {
    let high = if $depth == 0 { '1' } else { $"1-1/pow\(2,($depth - 1)\)" }
    0..<$channels | each {|i|
        # astats reports the maximum of this monotone cumulative rail count.
        let x = $"val\(($i)\)"
        $"st\(0,ld\(0\)+max\(lte\(($x),-1\),gte\(($x),($high)\)\)\)"
    } | str join '|'
}

def 'analysis moments' [path: string, n: int, expressions: record] {
    let branches = ($expressions | items {|tag, exprs|
        let expr = ($exprs | each {|e| $"($moment_scale)*\(($e)\)" } | str join '|')
        {$tag: $"aeval='($expr)',astats@($tag)=measure_perchannel=DC_offset:measure_overall=none"}
    } | reduce --fold {} {|item, acc| $acc | merge $item })
    analysis stats $path $"atrim=end_sample=($n)," $branches
}

def 'analysis moment' [stats: record, tag: string, channel: int] {
    (analysis number $stats $tag $channel 'DC offset') / $moment_scale
}

def 'analysis phase' [x: float, y: float] {
    if $x > 0 { ($y / $x) | math arctan } else if $x < 0 {
        (($y / $x) | math arctan) + (if $y < 0 { -$tau / 2 } else { $tau / 2 })
    } else if $y > 0 { $tau / 4 } else if $y < 0 { -$tau / 4 } else { 0.0 }
}

def 'analysis tone' [path: string, rows: table, expected: float, rate: int, n: int] {
    let seconds = $n / $rate
    let empty = {fundamental_hz: null, thdn_db: null, tone_window_seconds: $seconds, tone_note: 'No dominant steady tone near the expected frequency.'}
    if ($rows | all {|row| $row.rms_dbfs == null }) { return ($rows | each {|row| $row | merge $empty }) }
    if $expected * $seconds <= 8 or (($rate / 2) - $expected) * $seconds <= 8 {
        let too_short = ($empty | update tone_note 'Too few cycles or too close to Nyquist for a single-tone fit.')
        return ($rows | each {|row| $row | merge $too_short })
    }
    # The phase shift over a 1/8-window hop resolves offsets within ±4 FFT bins.
    # The overlapping Hann windows reject DC/other tones better than zero crossings.
    let shift = ($n // 8)
    let width = $n - $shift
    let a = $"if\(lt\(n,($width)\),sin\(PI*n/($width - 1)\)^2,0\)"
    let b = $"if\(gte\(n,($shift)\),sin\(PI*\(n-($shift)\)/($width - 1)\)^2,0\)"
    let w = $"2*PI*($expected)*n/($rate)"
    let waveforms = ($rows | each {|row| $"val\(($row.channel - 1)\)" })
    let iq = (analysis moments $path $n {
        aI: ($waveforms | each {|x| $"($x)*($a)*cos\(($w)\)" })
        aQ: ($waveforms | each {|x| $"-($x)*($a)*sin\(($w)\)" })
        bI: ($waveforms | each {|x| $"($x)*($b)*cos\(($w)\)" })
        bQ: ($waveforms | each {|x| $"-($x)*($b)*sin\(($w)\)" })
    })
    let frequencies = ($rows | each {|row|
        let i = $row.channel
        let ai = (analysis moment $iq aI $i)
        let aq = (analysis moment $iq aQ $i)
        let bi = (analysis moment $iq bI $i)
        let bq = (analysis moment $iq bQ $i)
        let phase = (analysis phase ($ai * $bi + $aq * $bq) ($ai * $bq - $aq * $bi))
        $expected + $phase * $rate / ($tau * $shift)
    })
    let waves = ($frequencies | enumerate | each {|f|
        let phase = $"2*PI*($f.item)*n/($rate)"
        {x: $"val\(($f.index)\)", c: $"cos\(($phase)\)", s: $"sin\(($phase)\)"}
    })
    let fit = (analysis moments $path $n {
        x: ($waves | get x)
        c: ($waves | get c)
        s: ($waves | get s)
        cc: ($waves | each {|v| $"($v.c)^2" })
        cs: ($waves | each {|v| $"($v.c)*($v.s)" })
        xc: ($waves | each {|v| $"($v.x)*($v.c)" })
        xs: ($waves | each {|v| $"($v.x)*($v.s)" })
    })
    # Solve the two normal equations with the DC term removed from all moments.
    let coefficients = ($rows | each {|row|
        let i = $row.channel
        let x = (analysis moment $fit x $i)
        let c = (analysis moment $fit c $i)
        let s = (analysis moment $fit s $i)
        let raw_cc = (analysis moment $fit cc $i)
        let cc = $raw_cc - $c * $c
        let ss = 1 - $raw_cc - $s * $s
        let cs = (analysis moment $fit cs $i) - $c * $s
        let xc = (analysis moment $fit xc $i) - $x * $c
        let xs = (analysis moment $fit xs $i) - $x * $s
        let det = $cc * $ss - $cs * $cs
        let a = ($ss * $xc - $cs * $xs) / $det
        let b = ($cc * $xs - $cs * $xc) / $det
        {dc: ($x - $a * $c - $b * $s), a: $a, b: $b}
    })
    let residual = ($waves | enumerate | each {|item|
        let k = ($coefficients | get $item.index)
        $"($item.item.x)-\(($k.dc)\)-\(($k.a)\)*($item.item.c)-\(($k.b)\)*($item.item.s)"
    } | str join '|')
    let measured = (analysis stats $path $"atrim=end_sample=($n)," {
        residual: $"aeval='($residual)',astats@residual=measure_perchannel=RMS_level:measure_overall=none"
    })
    $rows | each {|row|
        let i = $row.channel - 1
        let hz = ($frequencies | get $i)
        let k = ($coefficients | get $i)
        let fundamental = ($k.a ** 2 + $k.b ** 2) / 2
        let rms = (analysis number $measured residual $row.channel 'RMS level dB')
        # Below this level, rounding in the reported correlation moments can
        # mimic a small sinusoid on a constant input.
        let power_floor = ([1e-22 (($k.dc ** 2) * 1e-18)] | math max)
        if $fundamental <= $power_floor or (($hz - $expected) | math abs) * $seconds >= 3.9 {
            $row | merge $empty
        } else {
            let ratio = if $rms == null { null } else { $rms - 10 * ($fundamental | math log 10) }
            if $ratio != null and $ratio >= 0 { $row | merge $empty } else {
                let note = 'Approximate steady single-tone fit; first ≤1 s, DC removed, unweighted to Nyquist.'
                let below = $ratio == null or $ratio < -100
                $row | merge {
                    fundamental_hz: $hz
                    thdn_db: (if $below { null } else { $ratio })
                    tone_window_seconds: $seconds
                    tone_note: (if $below { $note + ' Residual below the reporting floor (-100 dB).' } else { $note })
                }
            }
        }
    }
}

# Measure sample levels on each channel of the first audio stream in a local file.
# Null levels represent silence (-infinity). Full-scale sample hits do not prove analog clipping.
export def 'audio measure' [
    path: string # Local audio file (PCM WAV recommended)
    --tone: float # Expected steady single-tone frequency in Hz; adds approximate THD+N
] {
    let input = ($path | path expand --strict)
    if ($input | path type) != file { error make {msg: 'Pass a local audio file.'} }
    analysis require ffmpeg
    analysis require ffprobe
    let probe = (^ffprobe -v error -protocol_whitelist file -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels,bits_per_raw_sample -of json $input | complete)
    if $probe.exit_code != 0 { error make {msg: ($probe.stderr | str trim)} }
    let stream = ($probe.stdout | from json | get --optional streams.0)
    if $stream == null { error make {msg: 'No audio stream in this file.'} }
    let channels = $stream.channels
    let rate = ($stream.sample_rate | into int)
    if $channels < 1 or $channels > 64 or $rate < 1 { error make {msg: 'Unsupported channel count or sample rate.'} }
    if $tone != null and not ($tone > 0 and $tone < $rate / 2) {
        error make {msg: $"Expected tone must be positive and below Nyquist \(($rate / 2) Hz\)."}
    }
    let pcm = ($stream.codec_name | parse -r '^pcm_[su](?<bits>8|16|24|32|64)(?:le|be|$)' | get --optional 0.bits)
    let depth = if $pcm == null { 0 } else {
        let raw = (try { $stream.bits_per_raw_sample | into int } catch { 0 })
        if $raw > 0 { $raw } else { $pcm | into int }
    }
    let rail_expr = (analysis detector $channels $depth)
    let stats = (analysis stats $input 'aformat=sample_fmts=dblp,' {
        base: 'astats@base=measure_perchannel=Peak_level+RMS_level+Number_of_NaNs+Number_of_Infs:measure_overall=Number_of_samples'
        rails: $"aeval='($rail_expr)',astats@rails=measure_perchannel=Max_level:measure_overall=none"
    })
    let samples = (analysis number $stats base overall 'Number of samples' | default 0 | into int)
    if $samples == 0 { error make {msg: 'Audio stream contains no samples.'} }
    let rows = (1..$channels | each {|ch|
        let bad = (analysis number $stats base $ch 'Number of NaNs') + (analysis number $stats base $ch 'Number of Infs')
        if $bad > 0 { error make {msg: 'Audio contains non-finite samples.'} }
        {
            channel: $ch
            sample_rate_hz: $rate
            samples: $samples
            rms_dbfs: (analysis number $stats base $ch 'RMS level dB')
            peak_dbfs: (analysis number $stats base $ch 'Peak level dB')
            full_scale_samples: (analysis number $stats rails $ch 'Max level' | into int)
        }
    })
    if $tone == null { $rows } else {
        analysis tone $input $rows $tone $rate ([$samples $rate 192000] | math min)
    }
}
