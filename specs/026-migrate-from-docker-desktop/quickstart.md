<!-- STE deviation: commands, paths, host names and link syntax stay verbatim. -->
# Quickstart: Move from Docker Desktop or OrbStack

## Detection with a fixture folder

1. Make a fixture home folder on the internal disk (a scratch folder; the external disk asks
   for macOS access and blocks the Debug app), with `Applications/OrbStack.app`, `.orbstack/run/docker.sock` (an empty file) and
   `.docker/contexts/meta/<sha>/meta.json` for the context `orbstack`.
2. Copy the Debug app to the same scratch folder and start it with `open -n --env GANTRY_HOSTS_PATH=<test hosts.json> --env
   GANTRY_MIGRATION_HOME=<fixture-home> <Gantry.app>`.
3. Run `scripts/gantry-ctl migrate`, then `snapshot /abs.png`. The sheet goes to
   `/abs-sheet.png` and shows OrbStack with the app, the socket and the context. Write the PNG
   to a folder on the internal disk: a write to the external disk waits for a macOS access
   prompt and blocks the app.

## Copy from nettop to this Mac

1. On `nettop.local`: `docker tag alpine:latest gantry-migtest/alpine:1` and make a volume
   `gantry-migtest-vol` with one file.
2. Add `nettop.local` and the Apple host to the test host list.
3. Run `gantry-ctl 'debug/migrate?host=nettop&target=Apple%20Container&images=gantry-migtest/alpine:1&volumes=gantry-migtest-vol'`.
   `gantry-ctl 'migrate?step=copy'` shows step 2 with the lists.
4. Check: `container image ls` shows the image. A `container run --rm -v
   gantry-migtest-vol:/v alpine md5sum /v/file` matches the source checksum. `nettop.local`
   still has the image and the volume.
5. Remove the test image and volume on both sides.
