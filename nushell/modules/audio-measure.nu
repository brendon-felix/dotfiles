const audio_measure_helper = path self audio-measure.py

def 'audio python' [] {
    if $nu.os-info.name == windows {
        if not (which py | is-empty) { return [py -3] }
        if not (which python | is-empty) { return [python] }
    } else if not (which python3 | is-empty) { return [python3] }
    error make {msg: 'Install Python 3 and put it on PATH.'}
}

def 'audio executable' [name: string] {
    let exe = (which $name | where type == external | get --optional 0.path)
    if $exe == null { error make {msg: $"Install ($name) and put it on PATH."} }
    $exe
}

# Record to a new 16-bit PCM WAV in a background job. The final path appears only on success.
export def 'audio record' [
    path: string # New .wav path in an existing directory
    length: duration = 3sec # Positive capture duration, at most one hour
    --input: string # ALSA PCM, AVFoundation audio index/name, or DirectShow audio name
] {
    if $length <= 0ns or $length > 1hr {
        error make {msg: 'Recording length must be positive and at most one hour.'}
    }
    if $input != null and ($input | str trim | is-empty) {
        error make {msg: '--input cannot be empty.'}
    }
    let output = ($path | path expand --no-symlink)
    if ($output | path parse | get extension | str lowercase) != wav {
        error make {msg: 'Output must have a .wav extension.'}
    }
    if ($output | path type) != null {
        error make {msg: $"Refusing to overwrite ($output)."}
    }
    if ($output | path dirname | path type) not-in [dir symlink] {
        error make {msg: 'The output directory must already exist.'}
    }

    let os = $nu.os-info.name
    let ffmpeg = (audio executable ffmpeg)
    let python = (audio python)
    let args = match $os {
        linux => {
            let um2 = 'hw:CARD=CODEC,DEV=0'
            let on_fermi = ((^hostname -s | str trim) == fermi)
            let device = ($input | default (if $on_fermi { $um2 } else { 'default' }))
            let launcher = if $on_fermi and $device == $um2 {
                if not ('/proc/asound/CODEC' | path exists) {
                    error make {msg: 'UM2 (ALSA card CODEC) is not connected.'}
                }
                let card = (^readlink /proc/asound/CODEC | str trim | str replace --regex '^card' '')
                let node = $"/dev/snd/pcmC($card)D0c"
                if not ($node | path exists) { error make {msg: $"No UM2 capture PCM node: ($node)."} }
                if (^test -w $node | complete).exit_code == 0 { [$ffmpeg] } else {
                    [sudo -n runuser -u (^id -un | str trim) -g audio -- $ffmpeg]
                }
            } else { [$ffmpeg] }
            [...$launcher -f alsa -i $device]
        }
        macos => {
            let device = ($input | default 'default')
            if ($device | str contains ':') {
                error make {msg: 'Pass an AVFoundation audio index or name without a video selector. Use the index if the name contains a colon.'}
            }
            [$ffmpeg -f avfoundation -i $"none:($device)"]
        }
        windows => {
            if $input == null { error make {msg: 'Windows requires --input with a DirectShow audio device name.'} }
            if ($input | str contains ':') {
                error make {msg: 'Pass only the DirectShow audio device name (without an additional video selector).'}
            }
            [$ffmpeg -f dshow -i $"audio=($input)"]
        }
        _ => { error make {msg: 'Audio recording is supported on Linux, macOS, and Windows.'} }
    }
    let seconds = ($length | into int) / 1_000_000_000
    # FFmpeg's duration has microsecond resolution. Avoid an empty output by rejecting tiny values.
    if $seconds < 0.000125 { error make {msg: 'Recording length must be at least 125 microseconds.'} }
    let id = (job spawn --auto-kill --description $"audio record ($output)" {
        run-external ...$python $audio_measure_helper record ($nu.pid | into string) $output ($seconds | into string) ...$args
    })
    {id: $id, path: $output}
}

# Measure sample levels on each channel of the first audio stream in a local file.
# Zero amplitude is null (-infinity dBFS). Full-scale sample hits do not prove analog clipping.
export def 'audio measure' [
    path: string # Local audio file (PCM WAV recommended)
    --tone: float # Expected steady single-tone frequency in Hz; adds a rough THD+N estimate
] {
    if $tone != null and not ($tone > 0 and $tone < 1_000_000) {
        error make {msg: 'Expected tone frequency must be positive and finite.'}
    }
    let input = ($path | path expand --strict)
    if ($input | path type) != file { error make {msg: 'Pass a local audio file.'} }
    let python = (audio python)
    let ffmpeg = (audio executable ffmpeg)
    let ffprobe = (audio executable ffprobe)
    let result = (run-external ...$python $audio_measure_helper measure $input $ffmpeg $ffprobe ($tone | default '' | into string) | complete)
    if $result.exit_code != 0 {
        error make {msg: ($result.stderr | str trim)}
    }
    $result.stdout | from json
}
