# Driving Gantry from scripts

## Links

Gantry opens `gantry://` links. Use them in Shortcuts, scripts or other apps:

| Link | Result |
| --- | --- |
| `gantry://open/dashboard` | Opens the dashboard. |
| `gantry://open/kubernetes` | Opens the Kubernetes browser. |
| `gantry://open/usage` | Opens Resource Usage: the running containers of all hosts in one table. |
| `gantry://open/<section>?host=<name>&item=<id or name>` | Opens a host section and selects an item. The sections are `overview`, `containers`, `images`, `builds`, `models` (Docker hosts with Docker Model Runner), `volumes`, `networks`, `machines`, `clusters`, `files` and `system`. |
| `gantry://palette` | Opens the command palette. |
| `gantry://settings` | Opens the settings. |
| `gantry://migrate?step=<step>` | Opens the assistant "Move from Docker Desktop or OrbStack" at a step: `hosts` (default), `copy` or `compose`. |

Without `host`, Gantry uses the first host. The `item` value can be an id, an id prefix or a name.

Example: `open "gantry://open/containers?item=web"`.

## Debug builds

A Debug build also listens on a Unix socket, `$TMPDIR/gantry-automation-<pid>.sock`. The socket takes one link on each line. Several Debug copies of the app can run at the same time, and the socket of each copy goes only to that copy. `scripts/gantry-ctl` finds the socket for you:

```
scripts/gantry-ctl open/clusters?item=dev
scripts/gantry-ctl snapshot /path/window.png   # PNG of the main window; an open sheet also goes to /path/window-sheet.png
scripts/gantry-ctl state /path/state.json      # current selection as JSON
scripts/gantry-ctl appearance light            # light, dark or system
```

Debug links for the menu bar activity:

```
scripts/gantry-ctl 'debug/pull?ref=alpine:3.20&host=Apple%20Container'   # start a pull without the sheet
scripts/gantry-ctl 'debug/activity?path=/path/activity.json'              # menu bar rows and running count as JSON
scripts/gantry-ctl 'debug/menubar?path=/path/menubar.png'                 # PNG of the menu bar panel, drawn off screen
scripts/gantry-ctl debug/cancel                                           # cancel the newest running operation
scripts/gantry-ctl 'debug/compose?action=pull&project=web&host=nettop'    # Compose pull (or action=down) without the confirmation
scripts/gantry-ctl 'debug/imagesearch?query=nginx&host=nettop&path=/path/search.png'   # search, select the first result, PNG of the sheet
scripts/gantry-ctl 'debug/imagesearch?query=ghcr.io/o/i&source=registry&path=/path/tags.png'   # tags of a repository on a registry
scripts/gantry-ctl 'debug/ask?q=stop%20web&host=Apple&path=/path/ask.png'   # Ask Gantry on a host, PNG of the answer and plan (nothing runs)
scripts/gantry-ctl 'debug/tab?name=changes'                               # select a tab of the open container (overview, logs, files, changes, …)
scripts/gantry-ctl 'debug/action?name=delete'                             # Delete key on the focused list (also undo, redo: Edit > Undo / Redo)
scripts/gantry-ctl 'debug/diagnostics?path=/path/report.zip'              # collect a diagnostics report and write the zip
scripts/gantry-ctl 'debug/diagnostics?path=/path/sheet.png&hostnames=1&ips=mask'   # PNG of the report sheet; options as in the sheet
scripts/gantry-ctl 'debug/window?width=900&height=700'                   # content size of the main window in points (width=0: the minimum)
scripts/gantry-ctl 'debug/volume?action=clone&volume=db&name=db-copy&host=nettop'   # clone, export, import or copy a volume without the sheet
scripts/gantry-ctl 'debug/volume?action=export&volume=db&file=/path/db.tar.gz'      # file: absolute path of the archive (export and import)
scripts/gantry-ctl 'debug/volume?action=copy&volume=db&host=Apple%20Container&target=nettop'   # copy to another host
scripts/gantry-ctl 'debug/migrate?host=nettop&target=Apple%20Container&images=alpine:3,redis:7&volumes=db'   # copy images and volumes from a Docker host to an Apple host, as the assistant does
scripts/gantry-ctl 'debug/devcontainer?path=/abs/project'                  # open the dev container sheet for a folder
scripts/gantry-ctl 'debug/devcontainer?path=/abs/project&host=Apple%20Container&start=1&shot=/path/devc.png'   # start it, PNG of the sheet when the run ends
```

`GANTRY_APP` selects the copy when more than one runs. Its value is a part of the path to the `.app`.

To show the move assistant with test data, start the app with `GANTRY_MIGRATION_HOME=<folder>`. The app then looks for Docker tools only below that folder: `<folder>/Applications`, `<folder>/bin`, `<folder>/.docker/contexts`, the sockets below `<folder>` and `<folder>/var/run/docker.sock`.

The snapshot needs no screen recording permission. It cannot draw the Liquid Glass material of the sidebar, so the sidebar can look blank.
