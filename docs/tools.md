# Tools

The Tools section of the app cleans up disk space.

## Disk space

Shows what takes space and removes what you pick: build folders, caches, finished worktrees,
old simulators and runtimes, Xcode device support, Android emulator snapshots. Every removal is a
click, a sheet that lists what goes, then Touch ID. There is no CLI for it, so an agent can't
remove anything. Anything that can hold work goes to the Trash. Once a week at most, Keyling
reminds you when finished worktrees pile up.

Details: [SECURITY.md, Tools](../SECURITY.md#tools-android-release) and
[Disk space](../SECURITY.md#disk-space-diskspaceswift).
