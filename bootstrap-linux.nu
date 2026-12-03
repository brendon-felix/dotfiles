# Registers the scheduled hooks (nushell/hooks.nu) as systemd user units.
# Safe to re-run: existing units are overwritten.
# Needs `loginctl enable-linger $USER` for startup/timers to run without a login session.

# use the repo this script lives in (fermi's host copy is not ~/Projects/dotfiles)
let hooks_dir = ($env.CURRENT_FILE | path dirname | path join nushell)
let units_dir = ('~/.config/systemd/user' | path expand)
mkdir $units_dir

if (^loginctl show-user $env.USER -p Linger | str trim) != 'Linger=yes' {
    print "Enabling linger so user units run at boot"
    ^loginctl enable-linger $env.USER
}

let schedules = [
    [name        interval];
    [every-1min  1min]
    [every-10min 10min]
    [every-1hr   1hr]
    [every-12hr  12hr]
    [every-1wk   1wk]
]

# runs at boot (user manager start, thanks to linger)
$"[Unit]
Description=Dotfiles startup hooks

[Service]
Type=oneshot
ExecStart=($nu.current-exe) ($hooks_dir | path join startup.nu)

[Install]
WantedBy=default.target
" | save -f ($units_dir | path join dotfiles-hooks-startup.service)

for s in $schedules {
    let unit = $"dotfiles-hooks-($s.name)"
    $"[Unit]
Description=Dotfiles hooks \(($s.name)\)

[Service]
Type=oneshot
ExecStart=($nu.current-exe) ($hooks_dir | path join run-hooks.nu) ($s.name)
" | save -f ($units_dir | path join $"($unit).service")

    $"[Unit]
Description=Dotfiles hooks timer \(($s.name)\)

[Timer]
OnBootSec=($s.interval / 1sec | into int)s
OnUnitActiveSec=($s.interval / 1sec | into int)s
AccuracySec=1s

[Install]
WantedBy=timers.target
" | save -f ($units_dir | path join $"($unit).timer")
}

^systemctl --user daemon-reload
^systemctl --user enable dotfiles-hooks-startup.service
for s in $schedules {
    print $"Enabling timer: dotfiles-hooks-($s.name)"
    ^systemctl --user enable --now $"dotfiles-hooks-($s.name).timer"
}
