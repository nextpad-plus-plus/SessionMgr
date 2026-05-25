# SessionMgr — Session Manager for Nextpad++ (macOS)

A native macOS port of [Michael Foster's SessionMgr plugin](https://github.com/mike-foster/npp-session-manager)
for [Nextpad++](https://github.com/nextpad-plus-plus/nextpad-plus-plus-macos)
(the macOS port of Notepad++).

Lets you keep **many named sessions** of open files instead of just one. Save
the current set of tabs as a session, switch to another, mark favorites for
one-click access from the Plugins menu, auto-save the current session as you
work.

## Features (v1.0)

- **Named sessions** — save the current set of tabs to a `.nextpad-session`
  file; switch between any number of them.
- **Sessions dialog** — filter, sort (alpha or date), load, save, new (empty
  or copy of current/selected), rename, delete, toggle favorite.
- **Favorites** — mark up to 20 sessions as favorites; they appear at the
  bottom of the Plugins ▸ Session Manager menu for one-click loading.
- **Auto-save** — current session is rewritten when you save a file, change
  language, or click a bookmark/fold margin. Toggleable in Settings.
- **Auto-load** — optionally restore the last session on startup.
- **Backup on startup** — settings + all session files copied to a `backup/`
  folder each time the app launches.
- **P2P API** — other plugins can drive SessionMgr via `NPPM_MSGTOPLUGIN`
  using the messages defined in [`src/SessionMgrApi.h`](src/SessionMgrApi.h).

## Deferred features (visible in Settings but disabled)

These are visible in the Settings dialog with explanatory tooltips so the
intent is preserved across upgrades; they require host changes that aren't
in Nextpad++ yet:

- **Show in title bar / status bar** — needs a host message to prepend the
  session name to the window title.
- **Global properties** — keeping bookmarks/folded lines/firstVisibleLine
  synchronized for the same file path across different sessions; requires
  the host to persist bookmarks + folds into `session.plist` first.
- **Use context menu** — Windows-only; macOS context menus use a different
  configuration model.

## File layout

```
~/.nextpad++/plugins/SessionMgr/
└── SessionMgr.dylib                        # the plugin

~/.nextpad++/plugins/Config/SessionMgr/
├── settings.plist                          # all plugin config + favorites + filters
├── sessions/
│   ├── Default.nextpad-session             # auto-created on first launch
│   ├── work.nextpad-session
│   └── …
└── backup/                                 # snapshot on each app launch
    ├── settings.plist
    └── sessions/
        └── …
```

Sessions are stored as **Apple property lists** (the same format Nextpad++
uses for its own `~/.nextpad++/session.plist`). This differs from the
Windows plugin, which uses Notepad++'s native session XML — the macOS host
saves sessions as plist via `NPPM_SAVECURRENTSESSION`, and SessionMgr just
passes the plugin's chosen path through that API. You don't need to parse
the file format yourself.

## Build

Prerequisites:

- macOS 11+ (Big Sur)
- Xcode command-line tools (or AppleClang 17)
- CMake 3.20+
- The host repo
  ([nextpad-plus-plus-macos](https://github.com/nextpad-plus-plus/nextpad-plus-plus-macos))
  checked out at a sibling path so the plugin can find
  `NppPluginInterfaceMac.h`.
- The Notepad++ Windows repo
  ([notepad-plus-plus](https://github.com/notepad-plus-plus/notepad-plus-plus))
  checked out at a sibling path so the plugin can find `Scintilla.h`.

Expected directory layout:

```
parent/
├── notepad-plus-plus/                # Win NPP source (for Scintilla.h)
├── notepad-plus-plus-macos/          # the host
└── nppPluginsMacOS/
    └── SessionMgr/                   # this repo
```

Build + install:

```bash
cd SessionMgr
cmake -S . -B build
cmake --build build
cmake --install build                 # copies to ~/.nextpad++/plugins/SessionMgr/
```

Quit and relaunch Nextpad++ to load the rebuilt dylib (a running host holds
the old `.dylib` open).

## Host requirements

Requires Nextpad++ v1.0.7 or newer. The plugin uses these host messages:

- `NPPM_SAVECURRENTSESSION`, `NPPM_LOADSESSION` (added in v1.0.7)
- `NPPM_MENUCOMMAND IDM_FILE_CLOSEALL` (41004) (added in v1.0.7)
- `NPPM_GETPLUGINSCONFIGDIR`, `NPPM_GETNPPVERSION`, `NPPM_MSGTOPLUGIN`
  (pre-existing)

## License

GPL v3+. See [`license.txt`](license.txt) for the full text (preserved from
the upstream Windows project).

Original Windows plugin © 2011, 2013–2015 Michael Foster
(<http://mfoster.com/npp/>). macOS port © 2026 the Nextpad++ project.

## Credits

- Don Ho and team — Notepad++
- Michael Foster — the original Windows SessionMgr plugin
- The Nextpad++ team — the macOS host port
