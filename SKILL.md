---
name: qrepo
description: Use when working with QRepo, the `qr` command, or a directory holding `.qrepo/config.json`. Covers checkpoints, status, diff, history, restore, tags, `.qrepoignore`, gc, sync/pull/push, conflicts and merging, `qr serve`, reading `qr --json` output from a script or editor, and changing or testing the QRepo source (qr.fpr, posix.c, text.fpr, merge.fpr). Do NOT use for git, GitHub, jj or Dropbox-style tools, for a repository that only has `.git`, for the older Sol implementation (qrepo-sol, format 1), or for general FP-RISC language questions that are not about this codebase.
---

# QRepo (`qr`)

QRepo checkpoints a directory of files and syncs it between devices through one
server. It is a native FP-RISC program over POSIX (`qr.fpr` policy, `posix.c`
file safety). It is a prototype, and it has no branches, staging area, partial
commits, revert, rebase, or force-push.

**Read first:** a write command in the wrong directory, a careless `sync`, or a new
ignore rule can reach every device. Before any `commit`, `sync`, `pull`, `push`,
`restore`, `gc` or `clone` in a workspace you did not create, run
`qr --root DIR status` and confirm with the user. Never read, print or copy
`.qrepo/server-token` or `.qrepo/remote-token`.

Verified 2026-12-01 at commit `435b5d0` on macOS arm64 with local directories
and a server on 127.0.0.1. Sections marked *untested* were read from code and docs only.

## Concepts

| Term | Meaning |
|---|---|
| root | The directory holding `.qrepo`. `--root DIR` must come **first**; without it the root is the current directory. Parents are **not** searched, unlike git. |
| checkpoint (commit) | Tree, parents, author (device name), time, message. Id is a full 64-hex SHA-256. |
| object | `.qrepo/objects/<sha256>` = `kind\n` + body; kind is `blob`, `tree` or `commit`. Trees and commits are JSON. |
| HEAD | Current checkpoint id. One line of work; merges have two parents. |
| REV | `HEAD`, a tag, or a full id. **No abbreviated ids, no `HEAD~1`.** |
| tag | Immutable local name for HEAD. Cannot be moved or deleted; never synced. |
| REMOTE_HEAD | Remote head **last observed**. `status` compares with it and never contacts the server. |
| device config | `.qrepo/config.json`, per device, never synced: `device` (author name, `local` until set), `merge-rules`. |

Versioned: UTF-8 paths and bytes only. Not versioned: permissions, executable
bit, symlinks, empty directories, special files, hardlink identity. Skipped
items appear in `status` as `skipped (not versioned): PATH -- reason`. Names
`.qrepo` (any case) and `.qr-tmp-*` are reserved.

## Which binary

`~/.local/bin/qr` may be a symlink to a checkout build older than the source.
On this date it lacked `files --json`, `history --page`, `show --max-bytes`,
`sync-plan` and `sync --require-remote/--expect-plan`. Run `qr --help` (prints
the one-line grammar, exit 0) and trust it over this file.
`--help` works **only as the sole argument**: `qr commit --help` creates a
checkpoint with the message `--help`.

## Local commands

```sh
mkdir ws && echo hi > ws/notes.txt       # the directory must already exist
qr --root ws init                        # makes .qrepo and a default .qrepoignore
qr --root ws commit "first checkpoint"   # everything eligible; "nothing changed" is exit 1
qr --root ws status                      # A/M/D lines or "clean", then a sync: line
qr --root ws status --json
qr --root ws files --json                # eligible working paths, ["a","b/c"]
qr --root ws tag v1                      # tags HEAD
qr --root ws history                     # "ID MESSAGE", newest first, first-parent only
qr --root ws history --json
qr --root ws history --page "" notes.txt # 30 entries a page; "" = HEAD, path "" = all files
qr --root ws diff                        # whole before and after texts, NOT a line diff
qr --root ws show v1 notes.txt           # exact bytes to stdout
qr --root ws show v1 notes.txt --max-bytes 65536
qr --root ws restore v1 notes.txt        # one FILE; exit 1 if it has edits since HEAD
qr --root ws restore v1 notes.txt --force
qr --root ws blame notes.txt             # or --json; line ranges are 0-based, end exclusive
qr --root ws ignore '*.tmp'              # appends one rule to .qrepoignore
qr --root ws config                      # prints this device's config
qr --root ws config device laptop        # set BEFORE the first commit
qr --root ws config merge-rules on       # or off
qr --root ws gc                          # verifies everything, then removes unreachable objects
qr --root ws recover                     # finish an interrupted checkout (any command does this too)
qr --root ws merge-json base.json left.json right.json   # paths relative to the root
```

- `restore` takes a file, not a directory, and changes only the working tree.
  To go back a whole version, restore each path and commit; nothing lists the
  paths of an old revision from the CLI (the workspace API's `files` does, or
  read `root_state` of the commit object, then that tree's JSON keys).
- `restore` brings back a deleted file (mode 0600, dirs 0700). Replacing a file keeps its mode.
- Use `--json` in scripts. `status --json` gives `head`, `device`, `sync`
  (`local-only`, `same`, `ahead`, `behind`, `diverged`), `conflicts`, `skipped`
  and `changes[]` with `path`, `change` (A/M/D), `text`, `added`, `removed`, `lines`.
- For a line diff: `diff <(qr --root ws show HEAD f) ws/f`.

## Ignore rules (`.qrepoignore`, versioned, one per line, `#` comments)

| Rule | Matches |
|---|---|
| `.DS_Store`, `*.tmp`, `build/` | no inner `/`: that component at **any depth** |
| `/notes.txt`, `docs/draft.md`, `docs/*.bak` | leading or inner `/`: anchored at the root |

`*` is any run of bytes within a component, `?` one byte; nothing else is
special: no `**`, no `!` negation. A rule matching a directory covers everything
below it.

**Ignoring an already versioned path records it as deleted** (`D path`) at the
next commit. The local file stays, but every other device that pulls that
checkpoint **removes its copy**. Verified. Ignore before the first commit.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | success |
| 1 | refused or failed, one-line reason (dirty tree, nothing changed, no such file, network, corrupt object) |
| 2 | usage: unknown command or bad argument count, bad port, bad `config` or `resolve` choice |
| 3 | `sync` only: conflict. `pull` reports a conflict as 1 |

Terse errors to know: `No such file or directory` often means "not a QRepo root"
(for `pull`/`push`, "no remote"; for `commit-merge`/`resolve`, nothing to settle).
`expected JSON string` from `show`/`restore` means the REV is unknown or abbreviated.

## Remote model

One server holds the canonical HEAD and objects; it serves one repository and one
request at a time, and **its working files are not updated by pushes** (its
`status` shows `D` lines; never commit there). Nothing syncs by itself except
the VS Code extension.

```sh
qr --root srv init && qr --root srv commit seed   # seed, so clones get .qrepoignore
qr --root srv serve 29873                         # 127.0.0.1; runs until killed
qr --root alice clone 29873                       # empty existing dir; port or http(s):// URL
qr --root alice remote http://127.0.0.1:29873     # (re)configure an existing repository
qr --root alice fetch                             # objects and REMOTE_HEAD only
qr --root alice pull                              # needs a clean tree; fast-forward or merge
qr --root alice push                              # fast-forward only, else "pull before pushing"
qr --root alice sync [--json]                     # commit ALL changes, pull, push, retry once
```

`sync --json` returns `state` (`synced`, `local` = no remote, `behind` = try
later, `conflict`), `committed`, `pulled`, `pushed`, `head`, `conflicts`. If the
server is unreachable it exits 1 **after** making the local commit.

Reviewed sync, which is safer for agents: run `sync-plan --json` (no network, gives `token`,
`status`, `outgoing`), show it, then
`sync --json --require-remote --expect-plan TOKEN`. It refuses with "workspace
changed since the sync preview" if anything moved.

Tokens: `serve-token` writes `.qrepo/server-token` (0600); restart `serve` after it.
With one, the server requires it on loopback too (else HTTP 401). `serve PORT
--address A` refuses without one. Clients take it with
`clone|remote URL --token-stdin < file`, never as an argument.

Direct HTTP access without a checkout (`POST /qrepo/workspace/v1`, ops `files`,
`file`, `history`, `write`): see [REMOTE](docs/2026-09-29-REMOTE.md#direct-workspace-api).
Verified: `files`, `write`, and HTTP 412 on a stale `expected`.

*Untested here:* HTTPS, nginx and tailnet deployment (`deploy/`), Linux and
FreeBSD, the macOS editor app, the VS Code extension.

## Merging and conflicts

A diverged `pull` or `sync` merges per file from the common ancestor:

- Different files, identical edits, uncontested deletions: merge.
- JSON (all three parse): fields merge; arrays and scalars are atomic. **Output is
  compact on one line** even if the input was pretty-printed.
- Text: line merge. Overlapping edits conflict. Touching edits (adjacent lines,
  both appending) conflict unless `config merge-rules on`, when both are kept,
  the remote's lines first.
- Binary (any NUL byte, so also UTF-16), delete against modify, multiple merge
  bases, unrelated histories: conflict or refusal.

On conflict HEAD and working files stay as they were; no markers are written into files.

```sh
qr --root bob conflicts [--json]          # base / ours / theirs for each region
qr --root bob resolve t.txt both          # ours | theirs | both (both: text only)
# or edit the conflicting file by hand; `qr show REMOTE_ID t.txt` prints theirs
qr --root bob commit-merge "settle"       # two parents; brings in the remote's other changes
qr --root bob push                        # or sync
```

Change only conflicting files before `commit-merge`; other edits make it
refuse. Until it runs, `sync` keeps returning 3. Do not run a plain `commit`
meanwhile: `commit-merge` then refuses ("HEAD moved since the conflict was
recorded"), and `resolve` still works from the **old** record, overwriting newer
content. To recover: `restore HEAD FILE --force`, `sync` (records afresh), resolve again.
Editors may pin with `--expect LOCAL REMOTE` on `resolve` and `commit-merge`.

## Data safety

- `sync` and `commit` take **everything** not ignored, including secrets and
  deletions. History is never pruned, so a committed secret stays in every clone.
  There is no amend or undo: restore the file and commit again.
- A tracked file replaced by a symlink becomes a deletion (`D`), with only a `skipped` note.
- Pull refuses a dirty tree and refuses to overwrite an untracked or ignored
  file. In a `sync` that refusal comes after the local commit.
- `restore --force` discards uncommitted edits with no backup. Commit first.
- One unreadable file makes every scanning command fail (`Permission denied`).
- Commands take an exclusive `command.lock` and wait for it; `serve` does not hold
  it between requests. Ordinary editors ignore it, so scan a quiet tree.
- Keep workspaces out of iCloud and Dropbox folders, and never edit `.qrepo` by hand.
- `gc` refuses if anything reachable is missing or corrupt, so it doubles as an integrity check.
- Format 1 (Sol) repositories are refused; there is no migration.
- More: [RISKS](docs/2026-10-04-RISKS.md), README "Safety and publication".
- [QSTORE](docs/2026-10-31-QSTORE.md) (chunking, compression, `qr store ...`) is a
  **proposal; none of it exists**.

## Development

Every build and test script is Sol, run from the repository root with the
FP-RISC release that `fpr.toml` pins (exactly 0.18.0; `fprmeta install 0.18.0`).

```sh
fpr sol build.sol                 # ./qr, about 35 s
fpr sol test.sol                  # rebuilds, then the full suite, loopback servers only
FPR=/path/to/fpr fpr sol build.sol   # any other compiler, which must be near the pin
fpr sol fetch-fprisc.sol          # optional: the compiler at fprisc.rev in deps/fprisc (slow, network)
```

- `fprisc-env.sol` picks the compiler: `FPR`, else `deps/fprisc` when it is at
  `fprisc.rev` and clean, else the `fpr.toml` release. `fprisc.rev` and the pin
  name the same commit. `FPRISC_URL=/path/to/fprisc fpr sol fetch-fprisc.sol`
  fetches the pin from a local checkout.
- In a sandbox set `HOME` and `XDG_CACHE_HOME` so compiler caches stay out of the real home.
- `test.sol` also builds `build/qr-fault` (`-DQREPO_TEST_FAULTS`) to kill the
  process around HEAD publication. Single suites: `fpr sol tests/check.sol`,
  `remote.sol`, `fixes.sol`, `sync.sol`, `textsync.sol` (set `QR_FAULT`; `QR`
  defaults to `./qr`). They share `tests/harness.sol`. `tests/workspace_api.sol`
  runs from `editor/test.sol`, not `test.sol`. There is no Python or shell
  script in the tree; keep it that way.
- Layout: `qr.fpr` commands (the `commands` string and `dispatch` near the end,
  keep them in step), `text.fpr` diff3 and blame, `merge.fpr` JSON merge,
  `posix.c` no-follow file access, hashing, streaming, `vscode/` extension,
  `editor/` and `swiftui/` macOS app.
- Rules: file contents stay in `posix.c`, streamed (peak memory must not follow
  file size); publish objects before HEAD; an error is reported, never read as
  an empty file; `default.qrepoignore` is duplicated as `defaultIgnore` in `qr.fpr`.
- Docs are dated and never renamed: add a page to [docs/README.md](docs/README.md).
