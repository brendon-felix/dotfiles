# Run by the OS scheduler at startup (registered by bootstrap-windows.nu).
nu ($env.CURRENT_FILE | path dirname | path join run-hooks.nu) startup
