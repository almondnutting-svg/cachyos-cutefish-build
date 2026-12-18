# Components and profiles

The default `full` profile builds every listed upstream component except Computer Use, which is an independent opt-in.

| Upstream repository | Role | Selection |
|---|---|---|
| `cutefish-toolkit` | C++20/Skia UI toolkit | Required |
| `cutefish-framework` | system-service clients, file/PDF facilities | Required |
| `cutefish-core` | session, system services, polkit agent, recorder | Required |
| `cutefish-compositor` | Wayland compositor, shell, dock, launcher, lock screen | Required |
| `filemanager` | file manager and desktop icon surface | Required |
| `icons` | default icon theme | Required |
| `wallpapers` | default wallpapers | Required |
| `settings` | system settings | Core + full |
| `terminal` | Cutefish terminal | Core + full |
| `xdg-desktop-portal-cutefish` | portal backend | Core + full |
| `cutefish-dm` | Cutefish display manager | Built in both; enabled only with `--enable-dm` |
| `qt-plugins` | Qt 6 integration | Full only |
| `text-editor` | text editor | Full only |
| `video-player` | video player using libmpv | Full only |
| `calendar` | calendar using libcurl/libical | Full only |
| `calculator` | calculator | Full only |
| `clock` | world clock/alarms/timers | Full only |
| `disk-utility` | disks, partitions, volumes and disk images | Full only |
| `preview` | image/PDF preview | Full only |
| `system-monitor` | system monitor | Full only |
| `cutefish-computer-use` | optional MCP server for interactive desktop use | Separate opt-in: `--with-computer-use` |

## Profiles

- `core`: required desktop foundations, useful desktop integration/data, Settings, Terminal, portal backend and Cutefish DM. It omits optional applications and Qt plugins.
- `full`: everything in core plus Qt plugins and every optional built-in application. This is the default.
- Computer Use is never added implicitly; use `--with-computer-use` to opt in. It requires Rust/Cargo and crates.io access.

The order in `config/components.conf` is significant. Each project must be installed before the next project is configured because downstream CMake packages discover upstream components under `/usr`. Do not alphabetize or reorder it. It is aligned with the [current upstream build guide](https://cutefish.org/docs/building/).
