# Scheduled hooks. Same design as pre-prompt/pre-execution in helpers.nu:
# each command returns a list of closures, which the runner calls in order.
# Add closures to the lists below; they run unattended (no prompts, no UI).

# Keep the continuous Obsidian sync service (`ob sync --continuous`) running.
# Only acts on machines that have the user unit installed (fermi); elsewhere
# the desktop app's own Sync does this job and must not be doubled up.
def ensure-obsidian-sync []: nothing -> nothing {
    if $nu.os-info.name != 'linux' { return }
    let unit = 'obsidian-sync.service'
    if (^systemctl --user cat $unit | complete).exit_code != 0 { return }
    if (^systemctl --user is-active --quiet $unit | complete).exit_code != 0 {
        ^systemctl --user start $unit
    }
}

# Runs once when the OS starts.
export def startup []: nothing -> list<closure> {
    [
        { ensure-obsidian-sync }
    ]
}

export def every-1min []: nothing -> list<closure> {
    []
}

export def every-10min []: nothing -> list<closure> {
    [
        { ensure-obsidian-sync }
    ]
}

export def every-1hr []: nothing -> list<closure> {
    []
}

export def every-12hr []: nothing -> list<closure> {
    []
}

export def every-1wk []: nothing -> list<closure> {
    []
}
