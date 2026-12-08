def 'audio check gain' [gain: float] {
    if not ($gain <= 0) {
        error make {msg: '--gain must be 0 dB or lower.'}
    }
}

def 'audio alsa' [gain: float, source: string, ...args: string] {
    # One foreground pipeline so Ctrl-C stops the decoder and player together.
    ^bash -o pipefail -c '
        gain=$1 source=$2
        shift 2
        pcm=(-r 48000 -b 16 -c 2 -e signed-integer -L -t raw -)
        player=(aplay -D default)
        if [[ $(hostname -s) == fermi ]]; then
            player=(aplay -D hw:CARD=CODEC,DEV=0)
            card=$(readlink /proc/asound/CODEC) || {
                printf "UM2 (ALSA card CODEC) is not connected.\n" >&2
                exit 1
            }
            if [[ ! -w /dev/snd/pcmC${card#card}D0p ]]; then
                player=(sudo -n runuser -u "$(id -un)" -g audio -- "${player[@]}")
            fi
        fi
        {
            case "$source" in
                tone)
                    sox -n "${pcm[@]}" synth "$1" "$2" "$3" gain "$gain" fade "$4" "$1" "$4"
                    ;;
                web)
                    wget -nv --timeout=15 --tries=1 -O - -- "$1" |
                        sox -t mp3 - "${pcm[@]}" gain "$gain"
                    ;;
                file)
                    sox -t mp3 "$1" "${pcm[@]}" gain "$gain"
                    ;;
            esac
        } | "${player[@]}" -t raw -f S16_LE -r 48000 -c 2
    ' audio $gain $source ...$args
}

def 'audio ffplay' [args: list<string>] {
    if (which ffplay | is-empty) {
        error make {msg: 'Install an FFmpeg build that includes ffplay and put it on PATH.'}
    }
    # ffplay can exit 0 after a playback error, so also check its error log.
    let result = (^ffplay -v error -nostats -nodisp -autoexit ...$args | complete)
    if ($result.exit_code != 0) or ($result.stderr | is-not-empty) {
        error make {msg: $"ffplay failed: ($result.stderr | str trim)"}
    }
}

# Generate a tone on the default output, or the UM2 on fermi. Ctrl-C stops playback.
export def 'audio tone' [
    frequency: float = 440 # Hz
    length: duration = 3sec
    --wave: string = sine # sine, square, or triangle
    --gain: float = -30 # Digital gain in dB
] {
    audio check gain $gain
    if not ($frequency > 0 and $frequency < 24000) {
        error make {msg: 'Frequency must be above 0 Hz and below 24 kHz.'}
    }
    if $wave not-in [sine square triangle] {
        error make {msg: '--wave must be sine, square, or triangle.'}
    }
    let seconds = ($length | into int) / 1_000_000_000
    if $seconds < (1 / 48000) {
        error make {msg: 'Length must be at least one sample (about 21 microseconds).'}
    }
    let fade = ([0.02 ($seconds / 2)] | math min)
    match $nu.os-info.name {
        linux => {
            audio alsa $gain tone ($seconds | into string) $wave ($frequency | into string) ($fade | into string)
        }
        macos | windows => {
            let sine = $"sin\(2*PI*($frequency)*t\)"
            let expr = match $wave {
                square => $"sgn\(($sine)\)"
                triangle => $"2/PI*asin\(($sine)\)"
                _ => $sine
            }
            let src = $"aevalsrc=($expr)|($expr):s=48000:d=($seconds):c=stereo"
            let filters = $"volume=($gain)dB,afade=t=in:d=($fade),afade=t=out:st=($seconds - $fade):d=($fade)"
            audio ffplay [-f lavfi -af $filters -i $src]
        }
        _ => { error make {msg: 'Audio playback is supported on Linux, macOS, and Windows.'} }
    }
}

export alias 'audio sine-wave' = audio tone --wave sine
export alias 'audio square-wave' = audio tone --wave square
export alias 'audio triangle-wave' = audio tone --wave triangle

# Play a local MP3 or stream one from HTTP(S). Ctrl-C stops playback.
export def 'audio play' [
    source: string # Local MP3 path or direct HTTP(S) URL
    --gain: float = -30 # Digital gain in dB
] {
    audio check gain $gain
    let web = $source =~ '^https?://'
    let input = if $web { $source } else { $source | path expand --strict }
    if not $web and ($input | path type) != 'file' {
        error make {msg: 'Pass an MP3 file or a direct HTTP(S) URL.'}
    }
    match $nu.os-info.name {
        linux => { audio alsa $gain (if $web { 'web' } else { 'file' }) $input }
        macos | windows => {
            let network = if $web { [-protocol_whitelist 'http,https,tcp,tls' -rw_timeout '15000000'] } else { [] }
            audio ffplay [...$network -f mp3 -vn -af $"volume=($gain)dB" -i $input]
        }
        _ => { error make {msg: 'Audio playback is supported on Linux, macOS, and Windows.'} }
    }
}

export alias 'audio mp3' = audio play
