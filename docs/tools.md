# Disk space

The app's Tools section has a disk space page. It shows what takes space and removes what you
pick: build folders, caches, finished git worktrees, old simulators and runtimes, Xcode device
support and Android emulator snapshots.

## Why it is safe to use

- **Only you can remove anything.** Each removal is a click, a sheet that lists what goes, then
  Touch ID. There is no CLI, socket or hook for it, so an agent can't remove anything.
- **Checked again at the click.** Your home folder, top-level folders, main checkouts and links
  are always refused. A build folder must still be ignored by git; a cache must be in its known
  place.
- **Work goes to the Trash.** Only build folders, caches, simulators, device support and emulator
  snapshots are deleted for good. Everything that can hold work goes to the Trash.
- **Worktrees.** A worktree that is locked, mid-rebase or in use is kept. One with uncommitted or
  new files is marked "check". A worktree counts as finished only when its branch was pushed and
  merged. Removing one keeps its branch and commits.
- **Simulators and emulators.** Booted simulators, runtimes in use and running emulators are kept.
  An emulator itself is never removed, only its snapshots.

At most once a week Keyling reminds you when finished worktrees pile up. It never removes on its
own.
