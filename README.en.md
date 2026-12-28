# NoSleep for macOS

[Русский](README.md)

Keep a MacBook awake for long jobs from a menu bar icon. Display wakefulness and login launch are separate options.

## Build and run

Use an Apple Silicon Mac with macOS 13 or later and Apple developer tools including Swift.

```sh
bash build.sh
open NoSleep.app
```

The script recreates and locally signs NoSleep.app in this directory. Move it to Applications and launch it there before enabling login launch.

## Controls and privileges

Click the menu bar icon to toggle system sleep prevention. A cup means awake and a moon means normal sleep. Changing this setting uses `pmset` and may request administrator approval. The screen saver option separately prevents idle display sleep while the lid is open.

Optional passwordless switching installs `/etc/sudoers.d/no-sleep` for the current user, allowing two specific sleep commands. Only with this rule can NoSleep automatically restore normal sleep at 10% battery or below when unplugged.

## Uninstall

Restore normal sleep, disable login launch and remove passwordless switching in the app. Check `pmset -g`, quit and delete the app. Removing the bundle alone leaves system settings in place.
