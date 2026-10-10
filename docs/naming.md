# Naming

**Meetfacts** is the product. **`meetfacts`** is the command.

| Where | Form |
|---|---|
| Anything a person reads — menus, settings, notifications, About, marketing | **Meetfacts** |
| The executable, and any sentence about running it (`meetfacts summarize --download`) | `meetfacts` |
| Paths, bundle identifier, log files, LaunchAgent label, config keys | `meetfacts` |
| The bundle on disk | `meetfacts.app` — it is a path |
| The name macOS displays for the bundle | **Meetfacts** (`CFBundleName`, `CFBundleDisplayName`) |

The split is the ordinary one: Git and `git`, Docker and `docker`. A product
name is capitalised because it is a name; a command is lowercase because
that is what you type.

The bundle keeps its lowercase filename because renaming it would move the
LaunchAgent's target, the Sparkle feed's expectations and the `~/.local/bin`
symlink — a rename with real breakage and no reader-facing benefit, since
macOS shows `CFBundleDisplayName` rather than the filename.

The same applies to HoldFn.
