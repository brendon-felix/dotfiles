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

def --env 'audio start' [] {
    let current = $env.NU_AUDIO_PLAYER?
    if $current != null and (audio job running $current.id) { return }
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
    let args = [--no-config --idle=yes --no-video --no-ytdl --no-input-terminal
        --msg-level=all=error --volume=31.6227766 --volume-max=100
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
                $env.NU_AUDIO_PLAYER = {id: $id, endpoint: $client}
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

# Play a tone in the background, replacing the current queue. Default gain on a fresh player: -30 dB.
export def --env 'audio tone' [
    frequency: float = 440 # Hz
    length: duration = 3sec
    --wave: string = sine # sine, square, or triangle
    --gain: float # Set the player's digital gain in dB before playing
] {
    if not ($frequency > 0 and $frequency < 24000) {
        error make {msg: 'Frequency must be above 0 Hz and below 24 kHz.'}
    }
    let seconds = ($length | into int) / 1_000_000_000
    if $seconds < (1 / 48000) {
        error make {msg: 'Length must be at least one sample (about 21 microseconds).'}
    }
    let fade = ([0.02 ($seconds / 2)] | math min)
    let sine = $"sin\(2*PI*($frequency)*t\)"
    let expr = match $wave {
        sine => $sine
        square => $"sgn\(($sine)\)"
        triangle => $"2/PI*asin\(($sine)\)"
        _ => { error make {msg: '--wave must be sine, square, or triangle.'} }
    }
    let source = $"av://lavfi:aevalsrc=($expr)|($expr):s=48000:d=($seconds):c=stereo,afade=t=in:d=($fade),afade=t=out:st=($seconds - $fade):d=($fade)"
    let volume = if $gain != null { audio gain to volume $gain }
    audio start
    if $volume != null { audio command set_property volume $volume | ignore }
    audio command loadfile $source replace | ignore
    audio command set_property pause false | ignore
}

export alias 'audio sine-wave' = audio tone --wave sine
export alias 'audio square-wave' = audio tone --wave square
export alias 'audio triangle-wave' = audio tone --wave triangle

# Resume playback, or replace the queue with a local MP3 or HTTP(S) URL.
export def --env 'audio play' [source?: string, --gain: float] {
    let input = if $source != null { audio input $source }
    let volume = if $gain != null { audio gain to volume $gain }
    if $input != null { audio start }
    if $volume != null { audio command set_property volume $volume | ignore }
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

# Get or set playback volume (0–100). This does not change system volume.
export def --env 'audio volume' [level?: float] {
    if $level != null {
        if not ($level >= 0 and $level <= 100) { error make {msg: 'Volume must be between 0 and 100.'} }
        audio start
        audio command set_property volume $level | ignore
    }
    audio command get_property volume
}

# Inspect the active player and its queue.
export def 'audio status' [] {
    {
        idle: (audio command get_property idle-active)
        paused: (audio command get_property pause)
        volume: (audio command get_property volume)
        playlist: (audio command get_property playlist)
    }
}
