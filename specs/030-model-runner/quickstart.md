<!-- STE deviation: commands and paths stay verbatim. -->
# Quickstart: Models Section

## Unit tests

```sh
cd Packages/DockerKit && swift test --scratch-path /Volumes/SanDisk2Tb/builds/gantry-031/model-runner/DockerKit --filter ModelRunner
cd Packages/AppCore && swift test --scratch-path /Volumes/SanDisk2Tb/builds/gantry-031/model-runner/AppCore --filter ModelRunner
```

## Live client check against a real DMR server (no Docker needed)

```sh
container run -d --name g31-dmr --memory 4g -p 127.0.0.1:12434:12434 docker/model-runner:latest
cd Packages/DockerKit && GANTRY_DMR_LIVE_URL=http://127.0.0.1:12434 swift test --scratch-path ... --filter liveModelRunner
container rm -f g31-dmr && container image rm docker/model-runner:latest
```

The live test pulls `ai/smollm2:135M-Q4_0` (about 92 MB), lists it, runs one prompt and removes it.

## UI check

Start a Debug build with a test host list that has a Docker host, and
`GANTRY_DEBUG_MODEL_RUNNER_URL=http://127.0.0.1:12434`. Then
`scripts/gantry-ctl "open/models?host=<name>"` and `snapshot`. An Apple host must not list
the section.
