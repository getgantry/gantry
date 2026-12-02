# Driving Gantry from scripts

## Links

Gantry opens `gantry://` links. Use them in Shortcuts, scripts or other apps:

| Link | Result |
| --- | --- |
| `gantry://open/dashboard` | Opens the dashboard. |
| `gantry://open/kubernetes` | Opens the Kubernetes browser. |
| `gantry://open/usage` | Opens Resource Usage: the running containers of all hosts in one table. |
| `gantry://open/<section>?host=<name>&item=<id or name>` | Opens a host section and selects an item. The sections are `overview`, `containers`, `images`, `volumes`, `networks`, `machines`, `clusters`, `files` and `system`. |
| `gantry://palette` | Opens the command palette. |
| `gantry://settings` | Opens the settings. |

Without `host`, Gantry uses the first host. The `item` value can be an id, an id prefix or a name.

Example: `open "gantry://open/containers?item=web"`.

## Debug builds

A Debug build also listens on a Unix socket, `$TMPDIR/gantry-automation-<pid>.sock`. The socket takes one link on each line. Several Debug copies of the app can run at the same time, and the socket of each copy goes only to that copy. `scripts/gantry-ctl` finds the socket for you:

```
scripts/gantry-ctl open/clusters?item=dev
scripts/gantry-ctl snapshot /path/window.png   # PNG of the main window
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
scripts/gantry-ctl 'debug/tab?name=changes'                               # select a tab of the open container (overview, logs, files, changes, …)
scripts/gantry-ctl 'debug/devcontainer?path=/abs/project'                  # open the dev container sheet for a folder
scripts/gantry-ctl 'debug/devcontainer?path=/abs/project&host=Apple%20Container&start=1&shot=/path/devc.png'   # start it, PNG of the sheet when the run ends
```

`GANTRY_APP` selects the copy when more than one runs. Its value is a part of the path to the `.app`.

The snapshot needs no screen recording permission. It cannot draw the Liquid Glass material of the sidebar, so the sidebar can look blank.
