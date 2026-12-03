# Scheduled hooks. Same design as pre-prompt/pre-execution in helpers.nu:
# each command returns a list of closures, which the runner calls in order.
# Add closures to the lists below; they run unattended (no prompts, no UI).

# Runs once when the OS starts.
export def startup []: nothing -> list<closure> {
    []
}

export def every-1min []: nothing -> list<closure> {
    []
}

export def every-10min []: nothing -> list<closure> {
    []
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
