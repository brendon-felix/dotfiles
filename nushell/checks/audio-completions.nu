# Test the completion engine without starting an audio player.
use std/assert
use ../modules *

def main [] {
    assert equal ('audio tone --wave ' | commandline complete | sort) [sine square triangle]
    assert equal ('audio tone --wave sq' | commandline complete) [square]
    assert equal ('audio noise ' | commandline complete | sort) [pink white]
    for head in ['audio tone' 'audio sine-wave' 'audio sweep 100 1000' 'audio noise pink' 'audio burst' 'audio two-tone 600 1700'] {
        assert equal ($"($head) --channel " | commandline complete | sort) [both left right]
        assert equal ($"($head) --invert " | commandline complete | sort) [both left none right]
    }
    assert equal ('audio calibrate --channel ' | commandline complete | sort) [left right]
    audio calibrate bench-left 0.025 | ignore
    audio calibrate bench-right 0.024 --channel right | ignore
    assert equal ('audio tone --profile bench-l' | commandline complete) [bench-left]
    print 'Audio completions passed.'
}
