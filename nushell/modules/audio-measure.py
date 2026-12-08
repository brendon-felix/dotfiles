"""Private FFmpeg capture and measurement helpers for audio-measure.nu."""

import array
import json
import math
import os
from pathlib import Path
import re
import select
import subprocess
import sys
import tempfile
import time


def supervise_record(shell_pid, *args):
    if os.name == "nt":
        return record(*args)
    # Nu can hard-kill its external job process. Keep the worker in a separate
    # session and let the kernel close its lifetime pipe when this process dies.
    shell_pid = int(shell_pid)
    if os.getppid() != shell_pid:
        return
    with subprocess.Popen(
        [sys.executable, __file__, "record-worker", *args],
        stdin=subprocess.PIPE, start_new_session=True,
    ) as worker:
        try:
            while os.getppid() == shell_pid:
                try:
                    status = worker.wait(timeout=0.1)
                except subprocess.TimeoutExpired:
                    continue
                if status:
                    sys.exit(status)
                return
        finally:
            worker.stdin.close()


def lifetime_ended():
    # The adapter never writes to stdin; readability means all writers closed.
    return bool(select.select([sys.stdin], [], [], 0)[0])


def record(output, seconds, *args, cancelled=lambda: False):
    if cancelled():
        return
    output = Path(output)
    if os.path.lexists(output):
        raise ValueError(f"Refusing to overwrite {output}.")
    # FFmpeg needs a seekable file to finalize WAV headers. Use a private
    # directory on the same filesystem, then publish without a clobber race.
    with tempfile.TemporaryDirectory(prefix=".nu-audio-", dir=output.parent) as folder:
        temporary = Path(folder) / "recording.wav"
        deadline = time.monotonic() + float(seconds) + 10
        with subprocess.Popen(
            [*args, "-hide_banner", "-loglevel", "error", "-nostdin", "-n", "-xerror",
             "-abort_on", "empty_output", "-map", "0:a:0", "-af", "asetpts=N/SR/TB",
             "-t", seconds, "-c:a", "pcm_s16le", "-rf64", "auto", str(temporary)],
            stdin=subprocess.DEVNULL,
        ) as capture:
            try:
                while not cancelled():
                    if time.monotonic() >= deadline:
                        raise ValueError("Capture timed out; no WAV was published.")
                    try:
                        status = capture.wait(timeout=0.1)
                    except subprocess.TimeoutExpired:
                        continue
                    if status:
                        raise ValueError(f"FFmpeg capture failed (status {status}); no WAV was published.")
                    if not cancelled():
                        os.chmod(temporary, 0o600)
                        os.link(temporary, output)
                    return
            finally:
                if capture.poll() is None:
                    # SIGTERM is forwarded through sudo and runuser; killing
                    # sudo first would prevent it from relaying the signal.
                    capture.terminate()
                    try:
                        capture.wait(timeout=4)
                    except subprocess.TimeoutExpired:
                        capture.kill()
                        capture.wait()


def db(amplitude):
    return 20 * math.log10(amplitude) if amplitude > 0 else None


def tone_estimate(samples, rate, expected):
    """Locate the peak near an expected frequency, then regress sine/cosine/DC."""
    n = len(samples)
    step = rate / n
    result = dict(fundamental_hz=None, thdn_db=None, tone_window_seconds=n / rate)
    if expected <= 8 * step or rate / 2 - expected <= 8 * step:
        return dict(result, tone_note="Too few cycles or too close to Nyquist for a single-tone fit.")

    mean = math.fsum(samples) / n
    signal = [sample - mean for sample in samples]
    if not any(signal):
        return dict(result, tone_note="No AC signal in the tone window.")
    weighted = [sample * (0.5 - 0.5 * math.cos(math.tau * i / (n - 1)))
                for i, sample in enumerate(signal)]

    def power(hz):
        omega = math.tau * hz / rate
        x = y = 0.0
        for i, sample in enumerate(weighted):
            phase = omega * i
            x += sample * math.cos(phase)
            y += sample * math.sin(phase)
        return x * x + y * y

    # One FFT-bin spacing on either side of a coarse peak brackets the Hann
    # main lobe. Reject peaks at the boundaries rather than extrapolating.
    grid = [expected + i * step for i in range(-4, 5)]
    best = max(range(len(grid)), key=lambda i: power(grid[i]))
    if best in (0, len(grid) - 1):
        return dict(result, tone_note="No interior peak near the expected tone (searched ±4 bins).")
    low, high = grid[best - 1], grid[best + 1]
    ratio = (math.sqrt(5) - 1) / 2
    left, right = high - ratio * (high - low), low + ratio * (high - low)
    lp, rp = power(left), power(right)
    for _ in range(30):
        if lp < rp:
            low, left, lp = left, right, rp
            right = low + ratio * (high - low)
            rp = power(right)
        else:
            high, right, rp = right, left, lp
            left = high - ratio * (high - low)
            lp = power(left)
    hz = (low + high) / 2

    omega = math.tau * hz / rate
    c = [math.cos(omega * i) for i in range(n)]
    s = [math.sin(omega * i) for i in range(n)]
    c_mean, s_mean = math.fsum(c) / n, math.fsum(s) / n
    c = [x - c_mean for x in c]
    s = [y - s_mean for y in s]
    cc = math.fsum(x * x for x in c)
    ss = math.fsum(y * y for y in s)
    cs = math.fsum(x * y for x, y in zip(c, s))
    xc = math.fsum(x * v for x, v in zip(c, signal))
    xs = math.fsum(y * v for y, v in zip(s, signal))
    determinant = cc * ss - cs * cs
    a = (ss * xc - cs * xs) / determinant
    b = (cc * xs - cs * xc) / determinant
    residual = math.fsum((v - a * x - b * y) ** 2 for v, x, y in zip(signal, c, s))
    fundamental = n * (a * a + b * b) / 2
    if fundamental <= residual or not math.isfinite(residual / fundamental):
        return dict(result, tone_note="Expected tone does not dominate the AC signal.")
    thdn = db(math.sqrt(residual / fundamental))
    # This is not a band-limited notch-filter or calibrated analyzer reading.
    note = "Single-tone fit; first ≤1 s, DC removed, unweighted to Nyquist. Use a steady tone."
    if thdn is None or thdn < -100:
        return dict(result, fundamental_hz=hz, thdn_db=None, tone_note=note + " Residual below the reporting floor (-100 dB).")
    return dict(result, fundamental_hz=hz, thdn_db=thdn, tone_note=note)


def measure(filename, ffmpeg, ffprobe, tone):
    expected = float(tone) if tone else None
    ffmpeg_errors = ("-v", "error", "-protocol_whitelist", "file")
    probe = subprocess.run(
        [ffprobe, *ffmpeg_errors, "-select_streams", "a:0", "-show_entries",
         "stream=codec_name,sample_rate,channels,bits_per_raw_sample", "-of", "json", filename],
        capture_output=True,
    )
    if probe.returncode:
        raise ValueError(probe.stderr.decode(errors="replace").strip() or "FFprobe failed.")
    streams = json.loads(probe.stdout)["streams"]
    if not streams:
        raise ValueError("No audio stream in this file.")
    stream = streams[0]
    channels, rate = int(stream["channels"]), int(stream["sample_rate"])
    if not (0 < channels <= 64 and 0 < rate):
        raise ValueError("Unsupported channel count or sample rate.")
    if expected is not None and not (0 < expected < rate / 2):
        raise ValueError(f"Expected tone must be below Nyquist ({rate / 2:g} Hz).")
    integer = re.match(r"pcm_[su](8|16|24|32|64)(?:le|be|$)", stream["codec_name"])
    if integer:
        depth = int(stream.get("bits_per_raw_sample", "0").replace("N/A", "0")) or int(integer[1])
        high = 1 - 2.0 ** (1 - depth)
    else:
        high = 1.0

    minimum = [0.0] * channels
    maximum = [0.0] * channels
    squares = [0.0] * channels
    hits = [0] * channels
    frames = 0
    # Stats stream over the entire file. Keep at most one second (and at most
    # 192k frames) only when requested for the tone fit.
    fit_frames = min(rate, 192000)
    tone_samples = [array.array("d") for _ in range(channels)] if expected is not None else []
    with tempfile.TemporaryFile() as errors, subprocess.Popen(
        [ffmpeg, *ffmpeg_errors, "-nostdin", "-xerror", "-i", filename, "-map", "0:a:0",
         "-c:a", "pcm_f64le", "-f", "f64le", "pipe:1"],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=errors,
    ) as decoder:
        while raw := decoder.stdout.read(4096 * channels * 8):
            if len(raw) % (channels * 8):
                raise ValueError("Incomplete sample frame in decoded audio.")
            samples = array.array("d")
            samples.frombytes(raw)
            if sys.byteorder == "big":
                samples.byteswap()
            for i in range(channels):
                values = samples[i::channels]
                lo, hi = min(values), max(values)
                energy = math.fsum(x * x for x in values)
                if not math.isfinite(energy):
                    raise ValueError("Audio contains non-finite or out-of-range samples.")
                minimum[i], maximum[i] = min(minimum[i], lo), max(maximum[i], hi)
                squares[i] += energy
                if lo <= -1.0 or hi >= high:
                    hits[i] += sum(x <= -1.0 or x >= high for x in values)
                if tone_samples and frames < fit_frames:
                    tone_samples[i].extend(values[:fit_frames - frames])
            frames += len(samples) // channels
        if decoder.wait():
            errors.seek(0)
            raise ValueError(errors.read().decode(errors="replace").strip() or "FFmpeg decode failed.")
    if not frames:
        raise ValueError("Audio stream contains no samples.")
    rows = []
    for i in range(channels):
        row = dict(channel=i + 1, sample_rate_hz=rate, samples=frames,
                   rms_dbfs=db(math.sqrt(squares[i] / frames)),
                   peak_dbfs=db(max(-minimum[i], maximum[i])), full_scale_samples=hits[i])
        if tone_samples:
            row.update(tone_estimate(tone_samples[i], rate, expected))
        rows.append(row)
    print(json.dumps(rows, allow_nan=False))


if __name__ == "__main__":
    command, *arguments = sys.argv[1:]
    try:
        if command == "record-worker":
            record(*arguments, cancelled=lifetime_ended)
        else:
            {"record": supervise_record, "measure": measure}[command](*arguments)
    except (ValueError, OverflowError, OSError) as error:
        sys.exit(f"Audio {command}: {error}")
