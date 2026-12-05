# 0011. Navigation history persists in its own state file

Status: Accepted

## Context

The window header has Back and Forward controls, and the Go menu has the same
commands. They move through a browser-style history of Worktree selections:
a Back stack and a Forward stack in `RootFeature.State`.

The selection itself persists in `catalog.json` (`selectedProjectID` and each
Project's `selectedWorktreeID`). The two history stacks do not persist. After
a restart the app shows the last Worktree, but Back and Forward are disabled.
The user sees this as lost history.

`catalog.json` has schema versions and is shared by builds of different
branches. Older builds can strip fields they do not know, or move a newer
catalog aside.

## Decision

1. **Scope.** Both the Back stack and the Forward stack persist. After a
   restart the user can go Back and Forward as before the quit.
2. **Storage.** The stacks live in a separate file,
   `<AppDirectories.stateDirectory>/navigation-history.json`
   (`~/.codans/state/` for release, the `-dev` directory for Debug). The file
   has one writer, the same as `notifications.json`: atomic-rename writes, a
   trailing debounce after each change, and a flush when the app quits. The
   file is not part of `catalog.json`.
3. **Cap.** Each stack holds at most 50 entries, in memory and on disk. When a
   push goes past the cap, the oldest entry is dropped.
4. **Load.** On launch, entries whose Worktree is not in the catalog are
   removed. Entries of archived Worktrees stay, because an unarchived Worktree
   becomes landable again. The current selection still comes from the catalog.
5. **Failure.** A file that is missing, unreadable, or from a newer version
   gives empty history. History loss never blocks launch.

## Reasons

- History is convenience state. A separate file keeps a damaged or stripped
  history away from the catalog, and keeps catalog schema changes away from
  history.
- Without a cap, a persisted stack grows for the life of the install.
- A Worktree ID is never reused, so an entry for a deleted Worktree can never
  land. It only takes a place under the cap.

## Trade-offs

- One more state file and one more store to keep in sync with the catalog.
- History older than 50 steps in one direction is lost.

## Reconsider when

- The app gets more than one main window with its own selection. Then each
  window needs its own history.
- History entries record more than a Worktree (for example a Tab or Pane).
