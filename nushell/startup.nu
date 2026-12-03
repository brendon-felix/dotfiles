# Run by the OS scheduler at startup/login (registered by the bootstrap scripts).
^$nu.current-exe ($env.CURRENT_FILE | path dirname | path join run-hooks.nu) startup
