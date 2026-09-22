# Naming

**Quill** is the product. **`quill`** is the command.

| Where | Form |
|---|---|
| Anything a person reads — menus, settings, notifications, About, marketing | **Quill** |
| The executable, and any sentence about running it (`quill summarize --download`) | `quill` |
| Paths, bundle identifier, log files, LaunchAgent label, config keys | `quill` |
| The bundle on disk | `quill.app` — it is a path |
| The name macOS displays for the bundle | **Quill** (`CFBundleName`, `CFBundleDisplayName`) |

The split is the ordinary one: Git and `git`, Docker and `docker`. A product
name is capitalised because it is a name; a command is lowercase because
that is what you type.

The bundle keeps its lowercase filename because renaming it would move the
LaunchAgent's target, the Sparkle feed's expectations and the `~/.local/bin`
symlink — a rename with real breakage and no reader-facing benefit, since
macOS shows `CFBundleDisplayName` rather than the filename.

The same applies to parrot.
