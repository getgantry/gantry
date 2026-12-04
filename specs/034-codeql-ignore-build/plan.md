<!-- STE deviation: spec-kit template headings, task format, product names, CLI flags and paths stay verbatim. -->
# Implementation Plan: CodeQL Ignores SwiftPM Dependency Checkouts

**Branch**: `ci/codeql-ignore-build` | **Date**: 2026-12-04 | **Spec**: [spec.md](spec.md)

## Summary

`.github/workflows/codeql.yml` is an advanced setup (no default setup). Add `.github/codeql/codeql-config.yml` with `paths-ignore: '**/.build/**'` and give it to `init` with `config-file`. Set `upload: never` and `output: sarif-results` on `analyze`. Then a `jq` step removes every result whose `artifactLocation.uri` has a `.build/` segment, and `upload-sarif` sends the file with the same category.

The filter uses `jq` on the runner and no third-party action, so the workflow gets no new dependency.

## Constitution Check

- Only CI configuration changes. No product code, strings or tests change.

## Files

- `.github/codeql/codeql-config.yml`
- `.github/workflows/codeql.yml`
