import Foundation
import Testing
import DockerKit
@testable import AppCore

@Suite("Dev container plan")
struct DevContainerPlanTests {
    static let workspace = URL(fileURLWithPath: "/Users/me/My App")

    static func location(_ config: String = ".devcontainer/devcontainer.json") -> DevContainerLocator.Location {
        .init(workspace: workspace, configFile: workspace.appendingPathComponent(config), alternatives: [])
    }

    static func plan(_ text: String, apple: Bool = true, config: String = ".devcontainer/devcontainer.json") throws -> DevContainerPlan {
        try DevContainerPlan.make(
            config: DevContainerConfig.parse(text), location: location(config), isAppleHost: apple,
            localEnv: ["PATH": "/usr/bin", "HOME": "/Users/me"]
        )
    }

    @Test func imageExampleGivesWorkspaceMountAndKeepAlive() throws {
        let plan = try Self.plan(DevContainerFixtures.cliImage)
        #expect(plan.image == .pull("ubuntu:latest"))
        #expect(plan.workspaceFolder == "/workspaces/My App")
        #expect(plan.containerName == "my-app-devcontainer")
        #expect(plan.recipe.volumes.first == .init(source: "/Users/me/My App", target: "/workspaces/My App"))
        #expect(plan.recipe.workdir == "/workspaces/My App")
        #expect(plan.recipe.entrypoint == "/bin/sh")
        #expect(plan.recipe.command == ["-c", DevContainerPlan.keepAliveScript])
        #expect(plan.recipe.env == [.init(key: "TEST_CE", value: "TEST_VALUE3")])
        #expect(plan.recipe.labels.contains(.init(key: DevContainerPlan.localFolderLabel, value: "/Users/me/My App")))
        #expect(plan.createSteps.map(\.title) == ["postCreateCommand"])
        #expect(plan.startSteps.isEmpty)
        #expect(plan.notes.isEmpty)
    }

    @Test func createRequestHasBindAndLabels() throws {
        let plan = try Self.plan(DevContainerFixtures.cliImage, apple: false)
        let request = plan.createRequest(isAppleHost: false)
        #expect(request.name == "my-app-devcontainer")
        #expect(request.hostConfig?.binds == ["/Users/me/My App:/workspaces/My App"])
        #expect(request.labels[DevContainerPlan.configFileLabel] == "/Users/me/My App/.devcontainer/devcontainer.json")
        #expect(request.entrypoint == ["/bin/sh"])
    }

    @Test func buildPathsAreRelativeToConfigFolder() throws {
        let plan = try Self.plan(DevContainerFixtures.templateDockerExistingDockerfile)
        guard case .build(let spec) = plan.image else { Issue.record("expected a build"); return }
        #expect(spec.contextPath == "/Users/me/My App")
        #expect(spec.dockerfile == ".devcontainer/Dockerfile")
        #expect(spec.tag == "devcontainer-my-app:latest")
        #expect(plan.recipe.image == "devcontainer-my-app:latest")
    }

    @Test func buildArgsTargetAndNotes() throws {
        let plan = try Self.plan(DevContainerFixtures.cliDockerfileWithTarget, config: ".devcontainer.json")
        guard case .build(let spec) = plan.image else { Issue.record("expected a build"); return }
        #expect(spec.contextPath == "/Users/me/My App")
        #expect(spec.dockerfile == "Dockerfile")
        #expect(spec.target == "desired-image")
        #expect(spec.buildArgs == ["VARIANT": "18-bookworm"])
        #expect(plan.notes.contains { $0.contains("--label test_build_options=success") })
        #expect(plan.notes.contains { $0.contains("ghcr.io/devcontainers/features/docker-in-docker:2") })
        #expect(plan.notes.contains { $0.contains("postAttachCommand") })
        #expect(plan.createSteps.map(\.title) == ["postCreateCommand", ])
        #expect(plan.startSteps.map(\.title) == ["postStartCommand"])
    }

    @Test func dockerfileOutsideContextFails() {
        let text = #"{"build": {"dockerfile": "../../Dockerfile", "context": "."}}"#
        #expect(throws: DevContainerPlan.PlanError.self) { try Self.plan(text) }
    }

    @Test func composeAndNoImageFail() {
        #expect(throws: DevContainerPlan.PlanError.compose) { try Self.plan(DevContainerFixtures.templateGoPostgres) }
        #expect(throws: DevContainerPlan.PlanError.noImage) { try Self.plan(#"{"name": "x"}"#) }
    }

    @Test func namedCommandsBecomeSteps() throws {
        let plan = try Self.plan(DevContainerFixtures.cliDockerfileWithParallelCommands, config: ".devcontainer.json")
        #expect(plan.createSteps.map(\.title) == [
            "postCreateCommand (post-create-command-1)", "postCreateCommand (post-create-command-2)",
        ])
        #expect(plan.startSteps.count == 2)
    }

    @Test func lifecycleOrder() throws {
        let plan = try Self.plan(#"""
        {"image": "x", "postCreateCommand": "c", "onCreateCommand": ["a", "b c"], "updateContentCommand": "u"}
        """#)
        #expect(plan.createSteps.map(\.title) == ["onCreateCommand", "updateContentCommand", "postCreateCommand"])
        #expect(plan.createSteps[0].display == "a 'b c'")
        #expect(plan.createSteps[0].argv.last?.hasSuffix("exec a 'b c'") == true)
    }

    @Test func workspaceMountAndFolder() throws {
        let plan = try Self.plan(#"""
        {
          "image": "x",
          "workspaceMount": "source=${localWorkspaceFolder},target=/src/${localWorkspaceFolderBasename},type=bind,consistency=cached",
          "workspaceFolder": "/src/${localWorkspaceFolderBasename}",
          "mounts": ["source=${localEnv:HOME}/.ssh,target=/root/.ssh,type=bind,readonly", {"type": "tmpfs", "target": "/tmp/x"},
                     {"target": "/data", "type": "volume"}],
          "overrideCommand": false
        }
        """#)
        #expect(plan.workspaceFolder == "/src/My App")
        #expect(plan.recipe.volumes == [
            .init(source: "/Users/me/My App", target: "/src/My App"),
            .init(source: "/Users/me/.ssh", target: "/root/.ssh", readOnly: true),
            .init(source: "my-app-data", target: "/data"),
        ])
        #expect(plan.notes.contains { $0.contains("type=tmpfs") })
        #expect(plan.recipe.entrypoint.isEmpty)
        #expect(plan.recipe.command.isEmpty)
    }

    @Test func portsAndRunArgs() throws {
        let plan = try Self.plan(#"""
        {"image": "x", "forwardPorts": [3000, "db:5432"], "appPort": ["8000:80", 3000],
         "runArgs": ["--name", "custom", "--cap-add=SYS_PTRACE", "-p", "9000:9000", "--user", "vscode"],
         "containerUser": "root"}
        """#)
        #expect(plan.recipe.ports.map { "\($0.host):\($0.container)" } == ["3000:3000", "8000:80", "9000:9000"])
        #expect(plan.forwardedPorts == [3000, 8000])
        #expect(plan.containerName == "custom")
        #expect(plan.recipe.user == "vscode")
        #expect(plan.notes.contains { $0.contains("db:5432") })
        #expect(plan.notes.contains { $0.contains("--cap-add=SYS_PTRACE") })
    }

    @Test func notesForUnusedSettings() throws {
        let plan = try Self.plan(#"""
        {"image": "x", "initializeCommand": "echo", "remoteUser": "vscode", "customizations": {}}
        """#)
        #expect(plan.notes.count == 3)
        #expect(plan.notes.contains { $0.contains("initializeCommand") })
        #expect(plan.notes.contains { $0.contains("vscode") })
        #expect(plan.notes.contains { $0.contains("customizations") })
    }

    @Test func templateOptionsStayInImage() throws {
        let plan = try Self.plan(DevContainerFixtures.templateRust)
        #expect(plan.image == .pull("mcr.microsoft.com/devcontainers/rust:2-1-${templateOption:imageVariant}"))
        #expect(plan.displayName == "Rust")
    }

    @Test func everyNonComposeFixtureMakesAPlan() throws {
        for fixture in DevContainerFixtures.all {
            let config = try DevContainerConfig.parse(fixture.text)
            if config.dockerComposeFile { continue }
            #expect(throws: Never.self, "\(fixture.name)") {
                _ = try DevContainerPlan.make(config: config, location: Self.location(), isAppleHost: true, localEnv: [:])
            }
        }
    }

    // MARK: - Shell

    @Test func preludeQuotesRemoteEnv() throws {
        let plan = try Self.plan(DevContainerFixtures.cliImage)
        let script = try #require(plan.createSteps.first?.argv.last)
        #expect(script.hasPrefix("cd '/workspaces/My App' 2>/dev/null || true\n"))
        #expect(script.contains("export CONTAINER_PATH=\"${PATH}\"\n"))
        #expect(script.contains("export LOCAL_PATH='/usr/bin'\n"))
        #expect(script.hasSuffix(#"echo "Val: $TEST" > /postCreateCommand.txt"#))
    }

    /// Runs the prelude in the Mac's `/bin/sh`: values come back byte for byte.
    @Test func preludeSurvivesTheShell() throws {
        let tricky = "{\n  \"fo$o\": \"ba'r\"\n} `x` \\ end"
        let variables = DevContainerVariables(localWorkspaceFolder: "/", containerWorkspaceFolder: "/", localEnv: [:])
        let prelude = DevContainerPlan.shellPrelude(
            workspaceFolder: "/", remoteEnv: ["T": tricky, "P": "${containerEnv:HOME}:x", "D": "${containerEnv:NOPE_X:a'b}"],
            variables: variables
        )
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", prelude + "printf '%s\\0%s\\0%s' \"$T\" \"$P\" \"$D\""]
        process.environment = ["HOME": "/h"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let parts = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        #expect(parts == [tricky, "/h:x", "a'b"])
    }

    @Test func slugAndShellNames() {
        #expect(DevContainerPlan.slug("My App!") == "my-app")
        #expect(DevContainerPlan.slug("…") == "workspace")
        #expect(DevContainerPlan.isShellName("A_1"))
        #expect(!DevContainerPlan.isShellName("1A"))
        #expect(!DevContainerPlan.isShellName("A-B"))
    }
}
