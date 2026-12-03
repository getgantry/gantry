<!-- STE deviation: commands and paths stay verbatim. -->
# Quickstart: live checks for spec 022

Prefix of test objects: `vc-`. Remove them after the checks, on this Mac and on `nettop.local`.

1. Apple host: `container volume create vc-src`, fill it with a random file and note its md5.
2. Clone `vc-src` to `vc-clone` in the Debug app. `md5sum` in a helper gives the same value.
3. Export `vc-src` as `.tar.gz`. `tar -tzf` lists `./rand.bin`.
4. Copy `vc-src` to `nettop.local` as `vc-copy`. On nettop: `docker run --rm -v vc-copy:/v alpine md5sum /v/rand.bin`.
5. Export `vc-copy` of nettop as `.tar.gz`, import it on the Apple host into `vc-back`. Same md5.
6. Import into a volume that holds files: the error "The target volume is not empty" shows, and the volume does not change.
