import Foundation
import Testing
@testable import AppCore

@Suite("Dev container JSONC and config")
struct DevContainerParserTests {
    @Test func everyOfficialExampleParses() throws {
        for fixture in DevContainerFixtures.all {
            #expect(throws: Never.self, "\(fixture.name)") { _ = try DevContainerConfig.parse(fixture.text) }
        }
    }

    @Test func stripsCommentsAndTrailingCommas() throws {
        let text = """
        // head
        {
          "a": "http://x//y", /* inline */ "b": [1, 2,],
          "c": { "d": "/* not a comment */", },
        }
        """
        let object = try JSONC.object(text)
        #expect(object["a"] as? String == "http://x//y")
        #expect((object["b"] as? [Int]) == [1, 2])
        #expect((object["c"] as? [String: String])?["d"] == "/* not a comment */")
    }

    @Test func keepsEscapedQuotesInStrings() throws {
        let object = try JSONC.object(#"{"a": "say \"hi\", // ok",}"#)
        #expect(object["a"] as? String == #"say "hi", // ok"#)
    }

    @Test func reportsLineOfInvalidJSON() {
        #expect(throws: JSONC.ParseError.unterminated(line: 2)) { try JSONC.object("{\n /* open\n") }
        do {
            _ = try JSONC.object("{\n\"a\": 1\n\"b\": 2\n}")
            Issue.record("expected an error")
        } catch {
            guard case .invalid(let line, _) = error else { Issue.record("wrong error \(error)"); return }
            #expect(line != nil)
        }
        #expect(throws: JSONC.ParseError.notAnObject) { try JSONC.object("[1]") }
    }

    @Test func imageTemplate() throws {
        let config = try DevContainerConfig.parse(DevContainerFixtures.cliImage)
        #expect(config.image == "ubuntu:latest")
        #expect(config.postCreateCommand == .shell(#"echo "Val: $TEST" > /postCreateCommand.txt"#))
        #expect(config.runArgs == ["-e", "TEST_CE=TEST_VALUE3"])
        #expect(config.remoteEnv["CONTAINER_PATH"] == "${containerEnv:PATH}")
        #expect(config.remoteEnv["TEST_ESCAPING"] == "{\n  \"fo$o\": \"ba'r\"\n}")
        #expect(config.ignoredKeys.isEmpty)
    }

    @Test func buildWithContextAndLegacyKeys() throws {
        let config = try DevContainerConfig.parse(DevContainerFixtures.templateDockerExistingDockerfile)
        #expect(config.build?.dockerfile == "Dockerfile")
        #expect(config.build?.context == "..")
        let legacy = DevContainerConfig(json: ["dockerFile": "../Dockerfile", "context": ".."])
        #expect(legacy.build?.dockerfile == "../Dockerfile")
        #expect(legacy.build?.context == "..")
    }

    @Test func buildTargetArgsOptionsAndFeatures() throws {
        let config = try DevContainerConfig.parse(DevContainerFixtures.cliDockerfileWithTarget)
        #expect(config.build?.target == "desired-image")
        #expect(config.build?.args == ["VARIANT": "18-bookworm"])
        #expect(config.build?.options == ["--label", "test_build_options=success"])
        #expect(config.features == ["codspace/myfeatures/helloworld", "ghcr.io/devcontainers/features/docker-in-docker:2"])
        #expect(config.postAttachCommand == .shell("touch /tmp/postAttachCommand.testmarker"))
    }

    @Test func namedCommandsAreSortedByName() throws {
        let config = try DevContainerConfig.parse(DevContainerFixtures.cliDockerfileWithParallelCommands)
        guard case .named(let entries) = config.postCreateCommand else {
            Issue.record("expected named commands"); return
        }
        #expect(entries.map(\.name) == ["post-create-command-1", "post-create-command-2"])
        #expect(DevContainerCommand(json: ["ls", "-la"]) == .exec(["ls", "-la"]))
        #expect(DevContainerCommand(json: "  ") == nil)
    }

    @Test func mountsInBothForms() throws {
        let config = try DevContainerConfig.parse(DevContainerFixtures.cliImageWithMounts)
        #expect(config.mounts == [DevContainerMount(
            type: "volume", source: "", target: "/home/test_devcontainer_config",
            raw: "type=volume,target=/home/test_devcontainer_config"
        )])
        let text = DevContainerMount.parse("source=${localEnv:HOME}/.ssh,target=/root/.ssh,type=bind,consistency=cached,readonly")
        #expect(text?.type == "bind")
        #expect(text?.source == "${localEnv:HOME}/.ssh")
        #expect(text?.readOnly == true)
        #expect(DevContainerMount.parse("type=bind,source=/a") == nil)
    }

    @Test func containerEnvKeepsSpecialCharacters() throws {
        let config = try DevContainerConfig.parse(DevContainerFixtures.cliImageContainerenvIssue)
        #expect(config.dockerComposeFile)
        #expect(config.containerEnv["VAR_WITH_BACK_SLASH"] == #"value with \back slash"#)
        #expect(config.containerEnv["Test_Message"] == "H\"\n\ne\"'''llo M:;a/t?h&^iKa%#@!``ni,sk_a-")
    }

    @Test func portsAndUnknownKeys() {
        let config = DevContainerConfig(json: [
            "image": "x", "forwardPorts": [3000, "db:5432", "8080"], "appPort": "9000:9001",
            "customizations": [:], "hostRequirements": [:], "containerEnv": ["N": 1, "B": true],
        ])
        #expect(config.forwardPorts == [.number(3000), .text("db:5432"), .number(8080)])
        #expect(config.appPort == [.text("9000:9001")])
        #expect(config.ignoredKeys == ["customizations", "hostRequirements"])
        #expect(config.containerEnv == ["N": "1", "B": "true"])
    }
}

@Suite("Dev container locator")
struct DevContainerLocatorTests {
    struct FakeFS: DevContainerFileSystem {
        var files: Set<String>
        var dirs: Set<String>
        func isFile(_ url: URL) -> Bool { files.contains(url.path) }
        func isDirectory(_ url: URL) -> Bool { dirs.contains(url.path) }
        func directories(in url: URL) -> [URL] {
            dirs.filter { ($0 as NSString).deletingLastPathComponent == url.path }.map { URL(fileURLWithPath: $0) }
        }
        func read(_ url: URL) throws -> String { "" }
    }

    @Test func prefersDevcontainerFolder() {
        let fs = FakeFS(files: ["/p/.devcontainer/devcontainer.json", "/p/.devcontainer.json"], dirs: ["/p", "/p/.devcontainer"])
        let location = DevContainerLocator.locate(URL(fileURLWithPath: "/p"), fileSystem: fs)
        #expect(location?.configFile.path == "/p/.devcontainer/devcontainer.json")
        #expect(location?.configFolder.path == "/p/.devcontainer")
    }

    @Test func fallsBackToRootFile() {
        let fs = FakeFS(files: ["/p/.devcontainer.json"], dirs: ["/p"])
        let location = DevContainerLocator.locate(URL(fileURLWithPath: "/p"), fileSystem: fs)
        #expect(location?.configFile.path == "/p/.devcontainer.json")
        #expect(location?.workspace.path == "/p")
    }

    @Test func picksFirstNestedConfiguration() {
        let fs = FakeFS(
            files: ["/p/.devcontainer/python/devcontainer.json", "/p/.devcontainer/node/devcontainer.json"],
            dirs: ["/p", "/p/.devcontainer", "/p/.devcontainer/python", "/p/.devcontainer/node"]
        )
        let location = DevContainerLocator.locate(URL(fileURLWithPath: "/p"), fileSystem: fs)
        #expect(location?.configFile.path == "/p/.devcontainer/node/devcontainer.json")
        #expect(location?.alternatives.map(\.path) == ["/p/.devcontainer/python/devcontainer.json"])
    }

    @Test func acceptsConfigurationFileAndRejectsEmptyFolder() {
        let fs = FakeFS(files: ["/p/.devcontainer/node/devcontainer.json"], dirs: [])
        let location = DevContainerLocator.locate(URL(fileURLWithPath: "/p/.devcontainer/node/devcontainer.json"), fileSystem: fs)
        #expect(location?.workspace.path == "/p")
        #expect(DevContainerLocator.locate(URL(fileURLWithPath: "/q"), fileSystem: FakeFS(files: [], dirs: ["/q"])) == nil)
    }
}

@Suite("Dev container variables")
struct DevContainerVariablesTests {
    let variables = DevContainerVariables(
        localWorkspaceFolder: "/Users/me/app", containerWorkspaceFolder: "/workspaces/app",
        localEnv: ["HOME": "/Users/me"]
    )

    @Test func replacesKnownVariables() {
        #expect(variables.substitute("${localWorkspaceFolder}/x") == "/Users/me/app/x")
        #expect(variables.substitute("/w/${localWorkspaceFolderBasename}") == "/w/app")
        #expect(variables.substitute("${containerWorkspaceFolderBasename}") == "app")
        #expect(variables.substitute("${localEnv:HOME}${localEnv:NONE}${localEnv:NONE:d}") == "/Users/med")
    }

    @Test func leavesUnknownVariables() {
        #expect(variables.substitute("a:${templateOption:imageVariant}") == "a:${templateOption:imageVariant}")
        #expect(variables.substitute("${containerEnv:PATH}") == "${containerEnv:PATH}")
        #expect(variables.substitute("${open") == "${open")
    }

    @Test func splitsContainerEnvReferences() {
        #expect(DevContainerVariables.containerEnvPieces("${containerEnv:PATH}:/x") == [
            .containerEnv("PATH", nil), .literal(":/x"),
        ])
        #expect(DevContainerVariables.containerEnvPieces("a${containerEnv:X:d}") == [.literal("a"), .containerEnv("X", "d")])
    }
}

@Suite("runArgs through the run command parser")
struct RunCommandParseOptionsTests {
    @Test func readsFormFlags() throws {
        let result = try RunCommandParser.parseOptions([
            "-e", "A=1", "-p", "8080:80", "--cap-add=SYS_PTRACE", "--security-opt", "seccomp=unconfined",
            "--name", "dev", "-v", "/a:/b:ro", "--memory", "2g",
        ])
        #expect(result.recipe.env == [.init(key: "A", value: "1")])
        #expect(result.recipe.ports.first?.host == "8080")
        #expect(result.recipe.name == "dev")
        #expect(result.recipe.volumes == [.init(source: "/a", target: "/b", readOnly: true)])
        #expect(result.recipe.memory == "2g")
        #expect(result.recipe.image.isEmpty)
        #expect(result.unsupported.map(\.raw) == ["--cap-add=SYS_PTRACE", "--security-opt seccomp=unconfined"])
    }

    @Test func reportsStrayWords() throws {
        let result = try RunCommandParser.parseOptions(["--privileged", "stray"])
        #expect(result.unsupported.map(\.raw) == ["--privileged", "stray"])
    }
}
