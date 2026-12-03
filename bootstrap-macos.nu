# Registers the scheduled hooks (nushell/hooks.nu) as launchd user agents.
# Safe to re-run: existing agents are replaced.
# LaunchAgents have no "at boot" trigger; startup runs at login (RunAtLoad).

let hooks_dir = ('~/Projects/dotfiles/nushell' | path expand)
let agents_dir = ('~/Library/LaunchAgents' | path expand)
let log = ('~/Library/Logs/dotfiles-hooks.log' | path expand)
let uid = (^id -u | str trim)
mkdir $agents_dir

let agents = [
    [name schedule interval];
    [startup     startup     null]
    [every-1min  every-1min  1min]
    [every-10min every-10min 10min]
    [every-1hr   every-1hr   1hr]
    [every-12hr  every-12hr  12hr]
    [every-1wk   every-1wk   1wk]
]

for agent in $agents {
    let label = $"dev.felixb.dotfiles-hooks.($agent.name)"
    let plist = ($agents_dir | path join $"($label).plist")
    let script = if $agent.interval == null { 'startup.nu' } else { 'run-hooks.nu' }
    let args = [$nu.current-exe ($hooks_dir | path join $script)]
        | append (if $agent.interval == null { [] } else { [$agent.schedule] })
        | each { $"        <string>($in)</string>" }
        | str join "\n"
    let trigger = if $agent.interval == null {
        "    <key>RunAtLoad</key>\n    <true/>"
    } else {
        $"    <key>StartInterval</key>\n    <integer>($agent.interval / 1sec | into int)</integer>"
    }
    $"<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
    <key>Label</key>
    <string>($label)</string>
    <key>ProgramArguments</key>
    <array>
($args)
    </array>
($trigger)
    <key>StandardOutPath</key>
    <string>($log)</string>
    <key>StandardErrorPath</key>
    <string>($log)</string>
</dict>
</plist>
" | save -f $plist

    print $"Registering launch agent: ($label)"
    try { ^launchctl bootout $"gui/($uid)/($label)" e>| ignore }
    ^launchctl bootstrap $"gui/($uid)" $plist
}
