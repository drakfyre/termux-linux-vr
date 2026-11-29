// Bun preload: report $FAKE_HOSTNAME as the hostname. Android leaves the kernel hostname
// at "localhost" and only root can change it. Used by ~/bin/claude-remote so Remote Control
// labels this device by name.
const name = process.env.FAKE_HOSTNAME;
if (name) { try { require("os").hostname = () => name; } catch (e) {} }
