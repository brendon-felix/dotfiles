export use audio-analysis.nu 'audio measure'

const capture_worker = path self audio-capture-worker.nu

# Record to a new 16-bit PCM WAV in a background job. The final path appears only on success.
export def 'audio record' [
    path: string # New .wav path in an existing directory
    length: duration = 3sec # Positive capture duration, at most one hour
    --input: string # ALSA PCM or AVFoundation audio index/name
] {
    if $length < 125us or $length > 1hr {
        error make {msg: 'Recording length must be between 125 microseconds and one hour.'}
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
    if $os not-in [linux macos] {
        error make {msg: 'Managed audio recording requires Linux or macOS.'}
    }
    if (which socat | is-empty) { error make {msg: 'Install socat for capture job supervision.'} }
    let ffmpeg = (which ffmpeg | where type == external | get --optional 0.path)
    if $ffmpeg == null { error make {msg: 'Install FFmpeg and put it on PATH.'} }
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
    }
    let request = ({path: $output, args: $args, seconds: (($length | into int) / 1_000_000_000 | into string), timeout_ns: ($length + 10sec | into int)} | to json --raw)
    # socat EXEC launches directly (no shell); quote the two fixed paths for its argv parser.
    let nu_exe = ($nu.current-exe | str replace --all '\' '\\' | str replace --all '"' '\"')
    let worker = ($capture_worker | str replace --all '\' '\\' | str replace --all '"' '\"')
    let target = $"EXEC:\"($nu_exe)\" -n \"($worker)\",setsid,pipes"
    let id = (job spawn --auto-kill --description $"audio record ($output)" {
        with-env {NU_AUDIO_CAPTURE_REQUEST: $request} {
            generate {|tick = 0| sleep 100ms; {out: '', next: $tick} } | to text
            | ^socat -t 5 - $target
        }
    })
    {id: $id, path: $output}
}
