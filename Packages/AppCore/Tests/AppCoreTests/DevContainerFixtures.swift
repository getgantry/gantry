import Foundation

/// Configurations from the official devcontainers repositories; see
/// `Fixtures/DevContainer/SOURCES.md`.
enum DevContainerFixtures {
    static func text(_ name: String) -> String {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/DevContainer")!
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    static var cliDockerArgDockerfile: String { text("cli-docker-arg-dockerfile") }
    static var cliDockerfileWithParallelCommands: String { text("cli-dockerfile-with-parallel-commands") }
    static var cliDockerfileWithTarget: String { text("cli-dockerfile-with-target") }
    static var cliDockerfileWithoutFeatures: String { text("cli-dockerfile-without-features") }
    static var cliExample: String { text("cli-example") }
    static var cliImage: String { text("cli-image") }
    static var cliImageContainerenvIssue: String { text("cli-image-containerEnv-issue") }
    static var cliImageWithFeatures: String { text("cli-image-with-features") }
    static var cliImageWithMounts: String { text("cli-image-with-mounts") }
    static var templateAlpine: String { text("template-alpine") }
    static var templateCpp: String { text("template-cpp") }
    static var templateDockerExistingDockerfile: String { text("template-docker-existing-dockerfile") }
    static var templateDockerInDocker: String { text("template-docker-in-docker") }
    static var templateGoPostgres: String { text("template-go-postgres") }
    static var templateJavascriptNode: String { text("template-javascript-node") }
    static var templateJekyll: String { text("template-jekyll") }
    static var templatePython: String { text("template-python") }
    static var templateRust: String { text("template-rust") }
    static var templateUbuntu: String { text("template-ubuntu") }

    static var all: [(name: String, text: String)] {
        [
            "cli-docker-arg-dockerfile",
            "cli-dockerfile-with-parallel-commands",
            "cli-dockerfile-with-target",
            "cli-dockerfile-without-features",
            "cli-example",
            "cli-image",
            "cli-image-containerEnv-issue",
            "cli-image-with-features",
            "cli-image-with-mounts",
            "template-alpine",
            "template-cpp",
            "template-docker-existing-dockerfile",
            "template-docker-in-docker",
            "template-go-postgres",
            "template-javascript-node",
            "template-jekyll",
            "template-python",
            "template-rust",
            "template-ubuntu",
        ].map { ($0, text($0)) }
    }
}
