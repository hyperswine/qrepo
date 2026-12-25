# QRepo Editor

A macOS prototype for editing Markdown and plain text in an existing native QRepo workspace.
Build it with the FP-RISC compiler and the Xcode Swift toolchain.

```sh
fpr sol editor/build.sol
open "build/QRepo Editor.app"
```

Build on Apple Silicon. The default build uses the FP-RISC 0.24.0 release
[`fpr.toml`](../fpr.toml) pins (or `deps/fprisc` at
[`fprisc.rev`](../fprisc.rev) when `fpr sol fetch-fprisc.sol` has built it). An explicit `FPR` override
must support `fpr build --embed`.
The bundle contains the native ExtBase/POSIX editor library and the Base/POSIX
`qr` executable.

## Notes and columns

- **File → Open Recent** lists up to eight successfully opened local workspaces.
  The start screen shows the latest four. **Clear Menu** removes these paths
  from the app's local preferences. Server addresses are excluded.
- **⌘N** creates and opens an empty Markdown or plain text note at the workspace
  root. Choose the format or include the extension. Existing files are protected.
- **⌘\** opens a second column. Choose a different file from the sidebar or
  create one with **⌘N**. Drag the divider to resize. Each column keeps its own
  text, Markdown mode and history. The highlighted header identifies the target
  for the sidebar and **⌘S**. Hover over a column for Save and Split controls.
- Use **⌘\** again to keep the active column. Save or resolve the other draft
  first. Close the split before switching workspaces, checkpointing or syncing.
  Automatic sync pauses while split. New notes and split editing require a
  local workspace without pending conflicts.

## See what changed

In local workspaces, the gutter compares each draft with the last checkpoint.
Green marks additions, blue marks replacements and red triangles mark deletions.
Orange dots compare the draft with the last saved text. Click a marker to see
the previous and current lines and copy the old text. **⌘S** clears the orange
dots. Checkpoint markers stay until you checkpoint or undo the changes.

The floating bar shows line counts against the checkpoint. Move the pointer
to the bottom of a column to reveal it again. Inline Markdown, source and
plain text use the same line positions. The rendered preview has no gutter.
Each comparison supports up to 1,600 lines across both versions combined.

The **Changes** sidebar separates unsaved drafts from saved additions (A),
modifications (M) and deletions (D). A file with both kinds appears twice.
Use **⌘R** to refresh changes made by other programs.

**⌘Return** refreshes the workspace and opens the checkpoint review.
Save drafts and close the second column before confirming. The checkpoint
includes all eligible saved changes, including files outside the editor.
The bundled CLI checks the reviewed workspace again before publishing.
If it changed, review the new list. This does not change Auto Sync or the
separate server Publish workflow.

## Workspace workflow

1. Select a format 2 repository with **Open Workspace**. To make a scratch
   workspace, add a text file to a new directory and run
   `qr --root DIRECTORY init`.
2. Filter **Files** in the sidebar with **Find files**, then select a result, or
   choose **File → Open File…**. Files must be UTF-8 and at most 256 KiB.
   Markdown files (`.md`, `.markdown`) open in **Inline**, which styles common
   Markdown as you type and reveals the source on the lines touched by the
   cursor or selection. **Source** shows the complete Markdown and **Preview**
   shows the rendered document. Plain text files (`.txt`) use a plain editor
   and show literal text in checkpoint history.
3. Choose **Save** or press **⌘S**. Save checks the file against the opened
   version and uses QRepo's descriptor-relative, atomic writer.
4. Review with **⌘Return** and choose **Checkpoint Workspace**. This checkpoints **all eligible workspace
   changes**, with a message based on the open file. Save and checkpoint are
   separate operations. **Sync** uses the workspace remote configured with
   `qr clone` or `qr remote`. Review the saved working changes and outgoing
   checkpoints, then choose **Confirm Sync** to run the bundled `qr sync`.
   Outgoing checkpoints are shown relative to the last observed remote head.
   Sync checks for a changed workspace before it creates a checkpoint or
   connects to the server, then checkpoints saved changes, pulls, and pushes. Save or resolve an
   open draft first. Sync refreshes the file list, history, and open file.
   When Sync reports a conflict, select a file in **Conflicts** to compare
   the local and incoming checkpoints. Use **Use Local**, **Use Incoming**,
   or **Use Both** for text conflicts. To edit a resolution by hand, choose
   **Edit Working File**, save it, then choose **Mark Saved Resolution**.
   **Commit Merge** becomes available after every file is marked resolved.
   Then review and confirm **Sync** to publish the merge. Resolution marks are kept for
   the current editor session and recorded conflict. After reopening the
   workspace, review any saved resolutions before committing the merge.
5. Select a checkpoint to preview the open file at that revision. **Compare
   With Draft** shows removed, added, and unchanged lines from the checkpoint
   to the current draft. **Back to Working Draft** returns to the editor.
   The comparison supports up to 1,600 lines across the two versions.
6. **Only This File** filters checkpoints whose file content or presence
   changed against their first parent. **Load More** walks toward older
   checkpoints. **Refresh** picks up changes made outside the app.
7. With a clean editor, **Restore Checkpoint…** opens the comparison. Review it
   and choose **Confirm Restore** to replace the working file. The app checks
   that the working file still matches what was opened. To record the restored
   content in QRepo, create a separate checkpoint.
8. Reopen a file to recover an unsaved draft. Choose **Recover Draft** to review
   it before saving, or **Discard Recovery** to remove the recovery copy.
   The editor shows a warning if the disk version has changed since the draft.

`main.fpr` owns the model, updates, commands and `std/ui` tree. SwiftUI projects
a small subset of `std/view` into native controls and implements the file pickers.
The [shared SwiftUI host](../swiftui/README.md) runs the linked FP-RISC library on a dedicated thread. In-memory
callbacks carry the same JSON events and views. Swift keeps pending text just
long enough for responsive typing and sends revisioned edits to FP-RISC.
During normal app termination Swift queues the pending edit before closing
the event stream and waits for FP-RISC to return. Accepted unsaved edits are stored under the workspace's
`.qrepo` directory, outside the checkpointed tree. Saving clears the recovery
copy. The sidebar respects QRepo ignore rules.

## Auto Sync

Enable **Auto Sync** in the **File** menu or **Workspace Actions** toolbar
menu for an open local checkout. It is off when you open a workspace and the
choice lasts until you switch workspaces or close the app. With a configured
remote, it checks about two seconds after enabling or saving, and every minute
while the editor is open. It uses the same checkpoint, pull, and push operation
as manual Sync.

Auto Sync waits while there is an unsaved or recovery draft, an open sync or
restore review, or a recorded merge conflict. Like the VS Code extension's
default policy, it holds uncommitted deletions and text changes that remove at
least ten lines and more than half the previous file. Use **Sync** to review
held changes and choose whether to send them. If conflicts were resolved
outside the editor, use **Refresh** to update the workspace state.

## Open a workspace directly over HTTP

Start a local server with `qr --root DIRECTORY serve 2005` on a workspace that
already has a checkpoint. In the editor, choose **Connect to Server…** and
enter `http://127.0.0.1:2005`. The editor lists the published Markdown and plain text files
and checkpoints from the [workspace API](../docs/2026-09-29-REMOTE.md).
Choose a file in the sidebar. **Publish** (or **⌘S**) saves the text as one
checkpoint on the server. A concurrent publish leaves your draft open.
Use **Refresh** to reopen the latest version. If you have an unsaved draft,
copy it first or cancel when the editor asks whether to discard it.

This direct connection supports a loopback server without authentication.
It works without a checkout and keeps drafts in memory for the session.
The checkout workflow continues to use the bundled `qr` for Sync and has
its own on-disk draft recovery.

## CI smoke test

After building, run `fpr sol editor/test.sol`. It verifies the signed app and linked
library, then uses the production Swift transport and the exact library in the
bundle to save and checkpoint a scratch file. Separate host processes check
that an unsaved draft survives shutdown, can be reopened and saved, and leaves
the previous checkpoint intact. It also checks Sync against a disposable
loopback `qr serve` instance. The conflict case uses two checkouts and
checks that an editor-resolved merge is published and pulled by the peer.
The direct workspace check opens and previews files through the linked
editor, rejects a stale publish while retaining the draft, then verifies a
successful publish reaches a regular replication peer.
This test runs without a GUI session.

The pinned FP-RISC runtime supports restarting the editor session in one
host process. The smoke test verifies that the second session opens with
fresh state and recovers the draft written by the first.
