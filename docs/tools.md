# Tools

The Tools section of the app builds and ships my-app, and cleans up disk space. Each page
shows its steps and a live log. The log stays in memory and is never written to disk.

## Disk space

Shows what takes space and removes what you pick: build folders, caches, finished worktrees,
old simulators and runtimes, Xcode device support, Android emulator snapshots. Every removal is a
click, a sheet that lists what goes, then Touch ID. There is no CLI for it, so an agent can't
remove anything. Anything that can hold work goes to the Trash. Once a week at most, Keyling
reminds you when finished worktrees pile up.

Details: [SECURITY.md, Tools](../SECURITY.md#tools-android-release) and
[Disk space](../SECURITY.md#disk-space-diskspaceswift).
