# Internal Nushell capture worker. The parent holds our stdin open through socat.
# Run detached so we can terminate FFmpeg and discard the partial WAV even if
# the parent shell or its record job is killed.

def 'capture job' [id: int] { job list | where id == $id | get --optional 0 }

def main [] {
    let request = ($env.NU_AUDIO_CAPTURE_REQUEST | from json)
    let output = $request.path
    let dir = (mktemp -d -p ($output | path dirname) '.nu-audio.XXXXXXXX')
    let temporary = ($dir | path join 'recording.wav')
    let args = $request.args
    let duration = $request.seconds
    let deadline = (date now) + ($request.timeout_ns | into duration)
    let args = [...$args -hide_banner -loglevel error -nostdin -n -xerror
        -abort_on empty_output -map '0:a:0' -af 'asetpts=N/SR/TB' -t $duration
        -c:a pcm_s16le -rf64 auto $temporary]
    let id = job spawn --description 'FFmpeg capture' {
        let result = (try { run-external ...$args | complete } catch {|err| {exit_code: 1, stderr: $err.msg} })
        $result | job send 0
    }
    try {
        # Each heartbeat lets us check the worker/deadline. EOF also unblocks us.
        open --raw /dev/stdin | lines
        | take while {|| (capture job $id) != null and (date now) < $deadline } | ignore
        let result = (try { job recv --timeout 0sec })
        if $result != null {
            if $result.exit_code != 0 {
                error make {msg: $"FFmpeg capture failed: ($result.stderr | str trim)"}
            }
            ^chmod 600 $temporary
            # link takes the exact destination path and fails if anything occupies it.
            ^link $temporary $output
        } else if (date now) >= $deadline {
            error make {msg: 'Capture timed out; no WAV was published.'}
        }
    } catch {|err| print --stderr $err.msg }

    let running = (capture job $id)
    if $running != null {
        # TERM is relayed by sudo and runuser to FFmpeg on headless fermi.
        for pid in $running.pids { try { kill --quiet --signal 15 $pid } }
        for _ in 1..40 {
            if (capture job $id) == null { break }
            sleep 100ms
        }
        if (capture job $id) != null { job kill $id }
    }
    rm --recursive --force $dir
}
