<!-- STE deviation: spec-kit template headings, task format, product names, CLI flags and paths stay verbatim. -->
# Tasks: CodeQL Ignores SwiftPM Dependency Checkouts

**Input**: `/specs/034-codeql-ignore-build/`

- [x] T001 [US1] Add `.github/codeql/codeql-config.yml` with `paths-ignore: '**/.build/**'` and give it to `init` with `config-file`
- [x] T002 [US1] Set `upload: never` and `output: sarif-results` on `analyze`, filter `.build` results with `jq` and upload with `upload-sarif` and the same category
- [x] T003 Check the filter on a sample SARIF file (a `.build` result goes, a `Sources/build` result and a result without a location stay) and run `actionlint` on the workflow
- [ ] T004 Check SC-001 on the CodeQL run of the pull request
