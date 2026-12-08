use audio-signal.nu *

# mpv's IPC can run commands. Use a private socket (Unix) or a unique local
# named pipe (Windows), never a network listener or a shared, predictable socket.
const unix_ipc = '
import json, socket, sys

endpoint, request = sys.argv[1:]
with socket.socket(socket.AF_UNIX) as sock:
    sock.settimeout(2)
    sock.connect(endpoint)
    sock.sendall(request.encode() + b"\n")
    for line in sock.makefile("rb"):
        if json.loads(line).get("request_id") == 1:
            sys.stdout.buffer.write(line)
            break
'

# Keep mpv tied to the Nushell process even if sudo/runuser would outlive it.
# mpv exits when its additional IPC connection on fd 0 closes.
const unix_player = '
import os, shutil, subprocess, sys

parent, directory, *argv = sys.argv[1:]
read_fd, write_fd = os.pipe()
try:
    with os.fdopen(read_fd, "rb") as lifetime:
        player = subprocess.Popen(argv, stdin=lifetime)
    while os.getppid() == int(parent):
        try:
            sys.exit(player.wait(timeout=0.25))
        except subprocess.TimeoutExpired:
            pass
finally:
    os.close(write_fd)
    shutil.rmtree(directory, ignore_errors=True)
'

const windows_ipc = '
$ErrorActionPreference = "Stop"
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8
$pipe = [IO.Pipes.NamedPipeClientStream]::new(".", $env:NU_AUDIO_PIPE, [IO.Pipes.PipeDirection]::InOut)
try {
    $pipe.Connect(100)
    $bytes = $utf8.GetBytes($env:NU_AUDIO_REQUEST + [char]10)
    $pipe.Write($bytes, 0, $bytes.Length)
    $reader = [IO.StreamReader]::new($pipe, $utf8)
    while ($true) {
        $read = $reader.ReadLineAsync()
        if (!$read.Wait(2000)) { throw "Timed out waiting for mpv" }
        $line = $read.Result
        if ($null -eq $line) { break }
        if (($line | ConvertFrom-Json).request_id -eq 1) {
            [Console]::WriteLine($line)
            break
        }
    }
} finally {
    $pipe.Dispose()
}
'

def 'audio ipc' [endpoint: string, command: list<any>] {
    let request = ({command: $command, request_id: 1} | to json --raw)
    let result = if $nu.os-info.name == windows {
        # Windows PowerShell expects UTF-16LE. This fixed script contains only ASCII.
        let script = ($windows_ipc | split chars | each {|c| $c | into binary | bytes add --end 0x[00] } | bytes collect | encode base64)
        with-env {NU_AUDIO_PIPE: $endpoint, NU_AUDIO_REQUEST: $request} {
            ^powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand $script | complete
        }
    } else {
        ^python3 -c $unix_ipc $endpoint $request | complete
    }
    if $result.exit_code != 0 {
        error make {msg: $"Could not contact mpv: ($result.stderr | str trim)"}
    }
    if ($result.stdout | is-empty) {
        if $command.0 == quit { return }
        error make {msg: 'mpv closed the connection without a reply.'}
    }
    let reply = ($result.stdout | from json)
    if $reply.error != success {
        error make {msg: $"mpv ($command.0): ($reply.error)"}
    }
    $reply.data?
}

def 'audio job running' [id: int] {
    job list | any {|job| $job.id == $id }
}

def 'audio command' [...command: any] {
    let player = $env.NU_AUDIO_PLAYER?
    if $player == null or not (audio job running $player.id) {
        error make {msg: 'No audio player in this shell. Start with audio play <path-or-url>, audio mp3, or audio tone.'}
    }
    audio ipc $player.endpoint $command
}

def --env 'audio start' [mode: string = music] {
    let current = $env.NU_AUDIO_PLAYER?
    if $current != null and (audio job running $current.id) {
        if $current.mode == $mode { return }
        audio stop
    }
    if (which mpv | is-empty) {
        error make {msg: 'Install mpv and put it on PATH (for example, brew install mpv).'}
    }
    let os = $nu.os-info.name
    if $os not-in [linux macos windows] {
        error make {msg: 'Audio playback is supported on Linux, macOS, and Windows.'}
    }
    if $os != windows and (which python3 | is-empty) {
        error make {msg: 'Install Python 3 for local mpv controls.'}
    }

    let device = if $os == linux and ((^hostname -s | str trim) == fermi) {
        if not ('/proc/asound/CODEC' | path exists) {
            error make {msg: 'UM2 (ALSA card CODEC) is not connected.'}
        }
        ['--audio-device=alsa/hw:CARD=CODEC,DEV=0' --audio-samplerate=48000 --audio-format=s16 --audio-channels=stereo]
    } else { [] }
    let player = [(which mpv | first | get path)]
    let launcher = if ($device | is-empty) { $player } else {
        let card = (^readlink /proc/asound/CODEC | str trim | str replace --regex '^card' '')
        if (^test -w $"/dev/snd/pcmC($card)D0p" | complete).exit_code == 0 { $player } else {
            [sudo -n runuser -u (^id -un | str trim) -g audio -- ...$player]
        }
    }
    let dir = if $os == windows { null } else { mktemp -d -p /tmp 'nu-audio.XXXXXXXX' }
    let endpoint = if $os == windows { random uuid } else { $dir | path join 'ipc' }
    let address = if $os == windows { '\\.\pipe\nu-audio-' + $endpoint } else { $endpoint }
    let client = if $os == windows { 'nu-audio-' + $endpoint } else { $endpoint }
    let volume = if $mode == bench { 100 } else { $env.NU_AUDIO_MUSIC_VOLUME? | default 31.6227766 }
    let args = [--no-config --idle=yes --no-video --no-ytdl --no-input-terminal
        --msg-level=all=error $"--volume=($volume)" --volume-max=100
        $"--input-ipc-server=($address)" ...$device]
    let id = job spawn --auto-kill --description 'audio player (mpv)' {
        if $os == windows {
            run-external ...$launcher ...$args
        } else {
            ^python3 -c $unix_player $nu.pid $dir ...$launcher ...$args --input-ipc-client=fd://0
        }
    }
    # Allow for cold launches, but wait only for IPC, not for a track to load.
    let deadline = (date now) + 5sec
    loop {
        if (date now) >= $deadline or not (audio job running $id) { break }
        if $os == windows or ($endpoint | path exists) {
            let ready = (try { audio ipc $client [get_property volume] | ignore; true } catch { false })
            if $ready {
                $env.NU_AUDIO_PLAYER = {id: $id, endpoint: $client, mode: $mode}
                return
            }
        }
        sleep 50ms
    }
    if (audio job running $id) { job kill $id }
    if $dir != null { rm --recursive --force $dir }
    error make {msg: 'mpv did not start. Check the mpv error above and audio device access.'}
}

def 'audio input' [source: string] {
    if $source =~ '^https?://' { return $source }
    let input = ($source | path expand --strict)
    if ($input | path type) != file {
        error make {msg: 'Pass an MP3 file or a direct HTTP(S) URL.'}
    }
    $input
}

def 'audio gain to volume' [gain: float] {
    if not ($gain <= 0) { error make {msg: '--gain must be 0 dB or lower.'} }
    # mpv cubes its software volume ratio. Convert dB to the 0–100 scale.
    100 * (10 ** ($gain / 60))
}

def --env 'audio signal' [source: string, seconds: any, opts: record, description: record] {
    let graph = (bench graph $source $seconds $opts)
    audio start bench
    audio command loadfile $"av://lavfi:($graph)" replace | ignore
    audio command set_property pause false | ignore
    $env.NU_AUDIO_PLAYER = ($env.NU_AUDIO_PLAYER | upsert signal ($description | merge $opts | insert duration_seconds $seconds))
}

# Generate a tone in the background at an independent peak dBFS level.
export def --env 'audio tone' [
    frequency: float = 440 # Hz
    length?: duration # Omit to play until stopped
    --wave: string = sine # sine, square, or triangle
    --level: float # Peak dBFS (default: -30)
    --gain: float # Backward-compatible spelling for --level
    --channel: string = both
    --invert: string # left, right or both
    --fade: duration = 20ms
    --volts: float # Target RMS voltage for a calibrated sine
    --profile: string # Calibration profile name
] {
    let hz = (bench frequency $frequency)
    let seconds = (bench seconds $length)
    let sine = $"sin\(2*PI*($hz)*t\)"
    let expr = match $wave {
        sine => $sine
        square => $"sgn\(($sine)\)"
        triangle => $"2/PI*asin\(($sine)\)"
        _ => { error make {msg: '--wave must be sine, square, or triangle.'} }
    }
    if $level != null and $gain != null { error make {msg: 'Use --level or --gain, not both.'} }
    let dbfs = if $volts != null {
        if $profile == null or $wave != sine or $level != null or $gain != null or not ($volts > 0) {
            error make {msg: 'Use positive --volts with --profile and a sine, without --level or --gain.'}
        }
        let cal = ($env.NU_AUDIO_CALIBRATIONS? | default {} | get --optional $profile)
        if $cal == null or $cal.channel != $channel or $cal.frequency_hz != $hz {
            error make {msg: 'Calibration must match the selected single channel and sine frequency.'}
        }
        $cal.level_dbfs + 20 * (($volts / $cal.measured_rms_v) | math log 10)
    } else {
        if $profile != null { error make {msg: '--profile requires --volts.'} }
        $level | default ($gain | default (-30))
    }
    audio signal (bench oscillator $expr $seconds) $seconds {level: $dbfs, channel: $channel, invert: $invert, fade: $fade} {
        type: $wave, frequency_hz: $hz, requested_rms_v: $volts, calibration: $profile
    }
}

export alias 'audio sine-wave' = audio tone --wave sine
export alias 'audio square-wave' = audio tone --wave square
export alias 'audio triangle-wave' = audio tone --wave triangle

# Sweep between two frequencies. Omit length to repeat indefinitely (10 sec per sweep by default).
export def --env 'audio sweep' [
    start: float
    end: float
    length?: duration # Single sweep; omit to repeat
    --linear
    --steps: int
    --dwell: duration # Time per step; overrides total length when present
    --level: float = -30
    --channel: string = both
    --invert: string
    --fade: duration = 20ms
] {
    let low = (bench frequency $start)
    let high = (bench frequency $end)
    if $dwell != null and $steps == null { error make {msg: '--dwell requires --steps.'} }
    let period = if $dwell == null { bench seconds ($length | default 10sec) } else { (bench seconds $dwell) * $steps }
    if $period < (1 / 48000) { error make {msg: 'The sweep must last at least one sample.'} }
    let sweep = (bench sweep $low $high $period $linear $steps)
    let cycle = if $length == null { $period }
    let seconds = if $length != null { $period }
    let expr = if $cycle == null { $sweep } else { bench repeat sweep $sweep $cycle }
    audio signal (bench oscillator $expr $seconds) $seconds {level: $level, channel: $channel, invert: $invert, fade: $fade, cycle_seconds: $cycle} {
        type: sweep, start_hz: $low, end_hz: $high, steps: $steps, scale: (if $linear { 'linear' } else { 'log' })
    }
}

# Play pink or white noise. --level sets a peak ceiling, not an RMS target.
export def --env 'audio noise' [
    color: string = pink
    length?: duration # Omit to play until stopped
    --level: float = -30
    --channel: string = both
    --invert: string
    --fade: duration = 20ms
    --seed: int = -1 # Pass a nonnegative seed for repeatable noise
] {
    let seconds = (bench seconds $length)
    audio signal (bench noise $color $seconds $seed) $seconds {level: $level, channel: $channel, invert: $invert, fade: $fade} {
        type: noise, color: $color, seed: $seed
    }
}

# Play repeated sine bursts, with independent fades on each pulse.
export def --env 'audio burst' [
    frequency: float = 1000
    length?: duration # Omit both length and --count for continuous bursts
    --on: duration = 100ms
    --off: duration = 400ms
    --count: int # Stop after this many pulses instead of a duration
    --level: float = -30
    --channel: string = both
    --invert: string
    --fade: duration = 5ms
] {
    let hz = (bench frequency $frequency)
    let on_seconds = (bench seconds $on)
    let off_seconds = (bench seconds $off)
    let edge = (bench seconds $fade)
    if $count != null and $length != null { error make {msg: 'Use a duration or --count, not both.'} }
    if $on_seconds < (1 / 48000) or $off_seconds < 0 or $edge < 0 or ($count != null and ($count < 1 or $count > 10000)) {
        error make {msg: 'Set --on to at least one sample, --off and --fade nonnegative, and --count to 1–10000.'}
    }
    let seconds = if $count == null { bench seconds $length } else {
        $on_seconds + ($count - 1) * ($on_seconds + $off_seconds)
    }
    let expr = (bench burst $hz $on_seconds $off_seconds $edge)
    # A finite duration can cut into a pulse, so taper that final edge as well.
    let tail_fade = if $length == null { 0sec } else { $fade }
    audio signal (bench oscillator $expr $seconds) $seconds {level: $level, channel: $channel, invert: $invert, fade: $tail_fade} {
        type: burst, frequency_hz: $hz, on_seconds: $on_seconds, off_seconds: $off_seconds, count: $count, pulse_fade: $fade
    }
}

# Play two equal sine tones. --level is the peak ceiling of their sum.
export def --env 'audio two-tone' [
    first: float
    second: float
    length?: duration # Omit to play until stopped
    --level: float = -30
    --channel: string = both
    --invert: string
    --fade: duration = 20ms
] {
    let a = (bench frequency $first)
    let b = (bench frequency $second)
    if $a == $b { error make {msg: 'Two-tone frequencies must differ.'} }
    let seconds = (bench seconds $length)
    let expr = $"\(sin\(2*PI*($a)*t\)+sin\(2*PI*($b)*t\)\)/2"
    audio signal (bench oscillator $expr $seconds) $seconds {level: $level, channel: $channel, invert: $invert, fade: $fade} {
        type: two-tone, frequencies_hz: [$a $b]
    }
}

# Save a measured sine reference for this shell. Keep the physical knob and load unchanged.
export def --env 'audio calibrate' [
    name: string
    measured_rms_v: float
    --channel: string = left
    --frequency: float = 1000
    --level: float = -30
] {
    if $name !~ '^[A-Za-z0-9_-]+$' or not ($measured_rms_v > 0 and (($measured_rms_v - $measured_rms_v) == 0)) or $channel not-in [left right] {
        error make {msg: 'Use a simple profile name, a positive finite RMS voltage, and a single channel.'}
    }
    let calibration = {channel: $channel, measured_rms_v: $measured_rms_v, frequency_hz: (bench frequency $frequency), level_dbfs: (bench level $level)}
    $env.NU_AUDIO_CALIBRATIONS = ($env.NU_AUDIO_CALIBRATIONS? | default {} | upsert $name $calibration)
    $calibration
}

# List this shell's voltage calibration references.
export def 'audio calibrations' [] { $env.NU_AUDIO_CALIBRATIONS? | default {} }

# Resume playback, or replace the queue with a local MP3 or HTTP(S) URL.
export def --env 'audio play' [source?: string, --gain: float] {
    let input = if $source != null { audio input $source }
    let volume = if $gain != null { audio gain to volume $gain }
    if $input != null { audio start music }
    if $volume != null {
        if $env.NU_AUDIO_PLAYER?.mode? != music { error make {msg: 'Use --level on a bench signal; --gain here is for music.'} }
        $env.NU_AUDIO_MUSIC_VOLUME = $volume
        audio command set_property volume $volume | ignore
    }
    if $input != null {
        audio command loadfile $input replace | ignore
    } else if (audio command get_property idle-active) and (audio command get_property playlist-count) > 0 {
        audio command playlist-play-index 0 | ignore
    }
    audio command set_property pause false | ignore
}

# Add local MP3 files or HTTP(S) URLs to the queue; start the first if idle.
export def --env 'audio mp3' [source: string, ...more: string] {
    let inputs = ([$source ...$more] | each {|item| audio input $item })
    audio start
    if (audio command get_property idle-active) {
        audio command set_property pause false | ignore
    }
    # append-play is supported by both mpv 0.41 and 0.42.
    for item in $inputs { audio command loadfile $item append-play | ignore }
}

# Pause the player. Use audio play to resume.
export def 'audio pause' [] { audio command set_property pause true | ignore }

# Stop playback, clear the queue, and shut down this shell's player job.
export def --env 'audio stop' [] {
    let player = $env.NU_AUDIO_PLAYER?
    if $player == null { return }
    if (audio job running $player.id) {
        try { audio ipc $player.endpoint [quit] | ignore }
        for _ in 1..20 {
            if not (audio job running $player.id) { break }
            sleep 50ms
        }
        if (audio job running $player.id) { job kill $player.id }
    }
    hide-env NU_AUDIO_PLAYER
}

def 'audio skip' [direction: int] {
    let playlist = (audio command get_property playlist)
    let current = ($playlist | enumerate | where {|entry| $entry.item.current? == true } | get --optional 0.index)
    let index = ($current | default (-1)) + $direction
    if $index >= 0 and $index < ($playlist | length) {
        audio command playlist-play-index $index | ignore
    }
}

# Go to the next queued track, if any.
export def 'audio next' [] { audio skip 1 }

# Go to the previous queued track, if any.
export def 'audio prev' [] { audio skip (-1) }

# Get or set music volume (0–100), without changing a bench signal or system volume.
export def --env 'audio volume' [level?: float] {
    if $level != null {
        if not ($level >= 0 and $level <= 100) { error make {msg: 'Volume must be between 0 and 100.'} }
        if $env.NU_AUDIO_PLAYER?.mode? == music and (audio job running $env.NU_AUDIO_PLAYER.id) {
            audio command set_property volume $level | ignore
        }
        $env.NU_AUDIO_MUSIC_VOLUME = $level
    }
    $env.NU_AUDIO_MUSIC_VOLUME? | default 31.6227766
}

# Inspect the active player, its stream format, and bench routing or music queue.
export def 'audio status' [--resolve-device] {
    let device = (audio command get_property audio-device)
    let mac_default = if $resolve_device and $device == auto and $nu.os-info.name == macos {
        try {
            ^system_profiler SPAudioDataType -json | from json | get SPAudioDataType | get _items | flatten
            | where {|item| $item.coreaudio_default_audio_output_device? == 'spaudio_yes' }
            | get --optional 0._name
        }
    }
    {
        mode: $env.NU_AUDIO_PLAYER?.mode?
        idle: (audio command get_property idle-active)
        paused: (audio command get_property pause)
        volume: (audio volume)
        output: {
            device: $device
            system_default_name: $mac_default
            driver: (try { audio command get_property current-ao })
            software_volume: (audio command get_property volume)
            pcm: (try { audio command get_property audio-out-params })
        }
        signal: $env.NU_AUDIO_PLAYER.signal?
        playlist: (audio command get_property playlist)
    }
}
