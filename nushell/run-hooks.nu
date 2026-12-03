use hooks.nu

# Run the closures of one scheduled hook list (see hooks.nu).
# Each closure is isolated: a failure is logged and the rest still run.
def main [
    schedule: string # startup, every-1min, every-10min, every-1hr, every-12hr or every-1wk
] {
    let hooks = match $schedule {
        startup => (hooks startup)
        every-1min => (hooks every-1min)
        every-10min => (hooks every-10min)
        every-1hr => (hooks every-1hr)
        every-12hr => (hooks every-12hr)
        every-1wk => (hooks every-1wk)
        _ => { error make -u {msg: $"unknown schedule: ($schedule)"} }
    }
    for hook in $hooks {
        try { do $hook } catch {|e| print -e $"hook failed [($schedule)]: ($e.msg)" }
    }
}
