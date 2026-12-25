# Contributing

Bug reports and pull requests are welcome.

One rule comes before all others: **the app must never lose, overwrite or forget a photo.** Any change to `Files.swift`, `Session.swift` or `Importer.swift` needs a test that fails without it.

| File | Job |
|---|---|
| `Files.swift` | Moving and copying one file safely |
| `Session.swift` | Which photos there are, choices, crash recovery |
| `Importer.swift` | Copying a card |
| `Images.swift` | Loading pictures, finding similar shots |
| `Model.swift` | What the window is doing, keys and swipes |
| `Views.swift`, `App.swift` | The window and menus |

Run `zsh scripts/test.sh` before you open a pull request. `VERBOSE=1 zsh scripts/test.sh` lists every check. The tests mount small temporary disk images.

To try the app on a folder: `open "build/Photo Sorter.app" --args -folder /path/to/photos`. Use copies.

The icon is drawn in `Resources/AppIcon.svg`. After a change run `swift scripts/icon.swift`.

Please do not add network access, tracking or outside packages. Never attach real client photos to an issue.
