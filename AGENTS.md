# Agent Instructions

- Use `make help` as the public surface for this repository.
- Keep shared policy in the `swift-mk` binary. Implement shared commands in [SwiftMkCore](Sources/SwiftMkCore) and analyzer rules in [SwiftCheckCore](Sources/SwiftCheckCore).
- New Swift files get an Xcode-style header. Run `git config user.name` and `git config user.email`, then stamp `Created by NAME <EMAIL> on YYYY-MM-DD`, substituting the two configured values and keeping the angle brackets around the address. Do not copy a commit `Co-authored-by` identity into a file header. Do not hardcode a person name. GitHub Actions disables the `file_header` rule because hosted runners have no git identity.
- Check `SWIFT_MK_DEV_DIR` before claiming which source a consumer repo is using.
- Keep baseline mutation behind `BASELINE_CONFIRM` and `BASELINE_TOKEN`.
- Do not add project-local lint targets to consumer repos when the shared target already exists.
- Keep packaging and update feeds in the consumer repository. Use `swift-mk codesign-run` for signing.
- Implement CI commands under `swift-mk ci`. Use [the declarative verification workflow](.github/workflows/_verify.yml) for both runner attempts. Keep the required `CI / swift / Verify` check in [the CI workflow](.github/workflows/_ci.yml).
- Define project-specific jobs in the caller. Do not restore Extra Targets or the `ci-diagnostics` watcher.
- Build releases from the workflow commit. Do not add candidate promotion or emergency commit overrides to release callers.
