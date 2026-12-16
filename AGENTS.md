# For coding agents

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. In short:

- Build: `swift build --build-tests`. No signing identity needed; don't run `./build.sh`.
- Test: `scripts/test.sh` (the same skips as CI). Add a test that fails on the old code.
- Keep pull requests small. The security rules each part keeps are in [docs/README.md](docs/README.md#security).
