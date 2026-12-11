# Mouse Remapper for macOS

A Swift-based daemon that remaps mouse buttons to keyboard shortcuts and provides configurable scroll direction control.

## Features

- 🖱️ Remap mouse buttons to keyboard shortcuts
- 📜 Separate scroll direction control for mouse and trackpad (Y-axis only)
- ⚙️ JSON-based configuration
- 🔄 Runs as a background daemon process

## Installation
```bash
# 1. Clone/create the project
git clone <repo> && cd MouseRemapper

# 2. Build and create the app bundle
make app

# 3. Install to /Applications
make install

# 4. Grant Accessibility Permissions
# Open System Preferences > Privacy & Security > Accessibility
# Click the lock icon to unlock
# Click "+" and add: /Applications/MouseRemapper.app
# Make sure the checkbox is enabled

# 5. Set up autostart (optional)
make autostart
```

## Usage

Once installed and permissions are granted, the daemon runs automatically in the background.

### Makefile Commands
```bash
make build      # Build the executable
make app        # Create app bundle
make install    # Install to /Applications
make autostart  # Set up automatic launch on login
make start      # Start the daemon
make stop       # Stop the daemon
make status     # Check if daemon is running
make logs       # View daemon logs
make uninstall  # Remove app and launch agent
make clean      # Clean build artifacts
```

### Managing the Daemon
```bash
# Start the daemon
make start

# Stop the daemon
make stop

# Check status
make status

# View logs in real-time
make logs

# View logs manually
cat /tmp/mouse-remapper.log
cat /tmp/mouse-remapper.error.log
```

## Configuration

The daemon uses a JSON config file at `~/.config/mouse-remapper/config.json`.

A default config is created automatically on first run:
```json
{
  "reverseMouseScroll": true,
  "reverseTrackpadScroll": false,
  "buttonMappings": [
    {
      "button": 3,
      "action": {
        "type": "key",
        "keyCode": 123,
        "modifiers": ["control"]
      }
    },
    {
      "button": 4,
      "action": {
        "type": "key",
        "keyCode": 124,
        "modifiers": ["control"]
      }
    }
  ]
}
```

### Configuration Options

**Scroll Settings:**
- `reverseMouseScroll`: Reverse Y-axis scrolling for mice only
- `reverseTrackpadScroll`: Reverse Y-axis scrolling for trackpad
- Note: X-axis (horizontal) scrolling is never reversed

**Button Mappings:**

Each button mapping has:
- `button`: Mouse button number (0=Left, 1=Right, 2=Middle, 3=Back, 4=Forward, 5+=Other)
- `action`: What to do when the button is pressed

**Action Types:**

1. **Keyboard Shortcut** (`type: "key"`):
```json
{
  "button": 3,
  "action": {
    "type": "key",
    "keyCode": 123,
    "modifiers": ["control", "shift"]
  }
}
```

2. **Mouse Button** (`type: "mouse"`):
```json
{
  "button": 3,
  "action": {
    "type": "mouse",
    "mouseButton": 1
  }
}
```

3. **Pass Through** (`type: "passthrough"`):
```json
{
  "button": 3,
  "action": {
    "type": "passthrough"
  }
}
```

4. **Shell Command** (`type: "shell"`):
```json
{
  "button": 6,
  "action": {
    "type": "shell",
    "copySelection": true,
    "command": "key=$(grep -oE '[A-Z][A-Z0-9]+-[0-9]+' | head -1); [ -n \"$key\" ] && open \"https://example.atlassian.net/browse/$key\""
  }
}
```
- `command` runs with `/bin/zsh -c` when the button is pressed. `/opt/homebrew/bin` and
  `/usr/local/bin` are prepended to `PATH`. Output and non-zero exits go to the daemon log.
- `copySelection` (default `false`) passes the selected text to the command, on stdin and as
  `$MR_SELECTION`. The selection is read through Accessibility; apps that do not expose it
  (Slack, VS Code, most terminals) get a simulated ⌘C, and the previous clipboard is put back.
  `$MR_SELECTION` is left empty for selections over 128 KiB (the environment counts against the
  system's argument limit); stdin always carries the full text.
- Commands run with `LANG=en_US.UTF-8` unless a locale is already set, so tools such as `pbcopy`
  handle non-ASCII text.
- Commands do not inherit MouseRemapper's Accessibility permission: they are started with macOS
  responsibility disclaimed (as terminals do), so a command that needs a privacy permission, such
  as `osascript` driving System Events, gets its own prompt. They also get default signal handling
  and none of the daemon's open files except stdin, stdout and stderr.

**Key Mappings** (`keyMappings`, optional): trigger any action except `mouse` from a key, for
example a mouse button that the mouse's own software sends as F18. The key's down, repeat and up
events are swallowed; the action runs once per press. Keyboard events are only tapped when at least
one key mapping is configured.
```json
"keyMappings": [
  { "keyCode": 79, "action": { "type": "shell", "copySelection": true, "command": "..." } }
]
```
F13–F20 key codes: F13=105, F14=107, F15=113, F16=106, F17=64, F18=79, F19=80, F20=90.

To find a button's number, press it and check `make logs`: unmapped buttons above 2 are logged as
`Button N pressed (unmapped)`.

### Key Codes Reference

Common key codes for use in configuration:

**Arrow Keys:**
- Left: 123
- Right: 124
- Up: 126
- Down: 125

**Common Keys:**
- Tab: 48
- Space: 49
- Escape: 53
- Return: 36
- Delete: 51

**Function Keys:**
- F1: 122
- F2: 120
- F3: 99
- F4: 118

**Modifiers:**
- `"control"` or `"ctrl"` - Control key
- `"shift"` - Shift key
- `"command"` or `"cmd"` - Command key
- `"option"` or `"alt"` - Option/Alt key

### Reloading Configuration

After editing the config file:
```bash
# Stop and restart the daemon
make stop
make start

# Or use launchctl directly
launchctl unload ~/Library/LaunchAgents/com.user.MouseRemapper.plist
launchctl load ~/Library/LaunchAgents/com.user.MouseRemapper.plist
```

## Troubleshooting

### Daemon won't start

1. Check if accessibility permissions are granted:
   - System Preferences > Privacy & Security > Accessibility
   - MouseRemapper.app should be in the list with checkbox enabled

2. Check logs for errors:
```bash
   cat /tmp/mouse-remapper.error.log
```

3. Try running manually to see errors:
```bash
   /Applications/MouseRemapper.app/Contents/MacOS/MouseRemapper
```

### Button mappings not working

1. Verify the daemon is running:
```bash
   make status
```

2. Check your config syntax:
```bash
   cat ~/.config/mouse-remapper/config.json
```

3. Look at the startup logs to see what mappings were loaded:
```bash
   cat /tmp/mouse-remapper.log
```

### Desktop switching not working

Make sure Mission Control shortcuts are enabled:
- System Preferences > Keyboard > Keyboard Shortcuts > Mission Control
- Enable "Move left a space" (^←) and "Move right a space" (^→)

## Uninstallation
```bash
# Remove app, daemon, and config
make uninstall

# Manually remove from Accessibility preferences:
# System Preferences > Privacy & Security > Accessibility
# Select MouseRemapper and click "-"

# Remove config (optional)
rm -rf ~/.config/mouse-remapper
```

## Project Structure
```
MouseRemapper/
├── Package.swift
├── Makefile
├── Info.plist
├── README.md
├── Sources/
│   └── MouseRemapper/
│       ├── main.swift
│       ├── MouseRemapper.swift
│       ├── ConfigManager.swift
│       ├── Config.swift
│       └── EventHandler.swift
└── Resources/
    └── config.example.json
```

## Building
```bash
# Development build
swift build

# Release build
swift build -c release

# Create app bundle
make app
```

## License

MIT