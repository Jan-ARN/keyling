# Update trust chain

Why an update can be trusted, step by step.

## Where releases come from

The release repository and the maintainer's public signing key are compiled into the app. The
check runs `git ls-remote` over ssh from `/`, so a checkout's own git config cannot redirect it.
Local tags, local commits and `refs/remotes/origin/*` never trigger an update, since an agent can
write them. git runs with `GIT_NO_REPLACE_OBJECTS`, so a `refs/replace/` ref can't show another
tree under the signed commit. The folder the update is built in is protected, so Claude Code
changing anything in it asks you first; a program that writes there by itself is not stopped.

## Before a release is offered

- The tag object is read by the hash `ls-remote` named, must name the listed commit, and must
  verify with `ssh-keygen -Y verify` against the compiled-in key. An unsigned or wrongly signed
  tag is never offered. A commit that changes `release-signers` changes nothing for a running app.
- The commit must be an ancestor of the repository's main branch.
- Release notes are shown from the verified tag, before Touch ID.

## Installing

- Only the app starts an update, after Touch ID. There is no CLI, socket, URL or hook for it.
- **Ready-made build.** The zip's SHA-256 must match, and a `.sig` over
  `tag + commit + checksum` must verify against the compiled-in key. The app inside must have the
  right bundle id, commit and version. It is then checked again in a fresh folder, code-signed
  with the local signing identity and swapped in.
- **Build on this Mac.** Used when there is no ready-made build or a check fails. Builds the
  verified tag in a clean worktree and a fresh build folder, and checks the commit and a clean
  tree before and after building.
- The swap requires a valid signature and the exact cdhash the build signed. On any failure the
  old app stays or is restored.

## Remaining risk

The window between CI uploading a build and the maintainer signing it, and build scripts that run
with your rights: [SECURITY.md](../../SECURITY.md#what-keyling-does-not-stop). Building on this
Mac from the signed tag has no such window.
