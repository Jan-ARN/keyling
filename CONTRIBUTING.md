# Contributing

```sh
git clone https://github.com/Jan-ARN/keyling.git && cd keyling
swift build --build-tests
scripts/test.sh                   # the tests CI runs; extra arguments go to swift test
```

You need macOS 26 and Xcode with its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`); CI builds and tests with Xcode 27.2. You need no signing
certificate for this: `swift build` is enough. `./build.sh` is only for installing a signed app
of your own ([Set up](docs/setup.md)).

Before you change code, read [Development](docs/development.md) (render checks, the integration
test) and [SECURITY.md](SECURITY.md) with the [security pages](docs/README.md#security):
most of Keyling is a security boundary, and those pages say what each part must keep refusing.

## Pull requests

- Keep them small: one change per pull request.
- A fix comes with a test that fails on the old code.
- CI (`scripts/test.sh`) must pass.
- Report security problems privately, as [SECURITY.md](SECURITY.md) says, not in an issue or pull request.
