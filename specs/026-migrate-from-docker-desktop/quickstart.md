<!-- STE deviation: commands, paths, host names and link syntax stay verbatim. -->
# Quickstart: Move from Docker Desktop or OrbStack

## Detection with a fixture folder

1. Make a fixture home folder below `/Volumes/SanDisk2Tb/builds/gantry-031/migrate/fixture-home`
   with `Applications/OrbStack.app`, `.orbstack/run/docker.sock` (an empty file) and
   `.docker/contexts/meta/<sha>/meta.json` for the context `orbstack`.
2. Start the Debug app with `open -n --env GANTRY_HOSTS_PATH=<test hosts.json> --env
   GANTRY_MIGRATION_HOME=<fixture-home> <Gantry.app>`.
3. Run `scripts/gantry-ctl migrate`, then `snapshot /abs.png`. The sheet shows OrbStack with
   the app, the socket and the context.

## Copy from nettop to this Mac

1. On `nettop.local`: `docker tag alpine:latest gantry-migtest/alpine:1` and make a volume
   `gantry-migtest-vol` with one file.
2. Add `nettop.local` and the Apple host to the test host list.
3. Run `gantry-ctl debug/migrate?host=nettop&target=Apple%20Container&images=gantry-migtest/alpine:1&volumes=gantry-migtest-vol`.
4. Check: `container image ls` shows the image. A `container run --rm -v
   gantry-migtest-vol:/v alpine md5sum /v/file` matches the source checksum. `nettop.local`
   still has the image and the volume.
5. Remove the test image and volume on both sides.
