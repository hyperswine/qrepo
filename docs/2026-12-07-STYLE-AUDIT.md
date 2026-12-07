# Style and safety audit · 7 December 2026

Kind: catalogue only. No code was changed in the audit, and this pull request adds documentation only. It is the per-repo extract of a survey of the hyperswine fpr/Sol trees (ARI-53), measured against fprisc's own style docs.

Scanned from this repo's origin default branch at `4a9580f6514a` (`4a9580f6514aa97c804f742d2a560e4e3915d274`), 6–7 December 2026, Australia/Sydney (AEDT, UTC+11).

## Summary

QRepo produced **15** findings (2 high, 4 med, 9 low). The highs are blanket `unsafe extbase.` / `unsafe base.` headers on `editor/main.fpr` and `qr.fpr`. Further `unsafe extbase.` headers appear on the SwiftUI examples (med).

QRepo is the only application tree that already writes many effect annotations (**117**) and 7 `| effect IO` marks, but **none** of its 11 `.fpr` files are on `profile base, effects.`. There are 6 functions of 60 lines or more (`update` 98, `perform` 60, `runCycle` 105). The toolchain is already pinned to fprisc 0.18.0 via `fpr.toml`.

| severity | findings |
|---|---|
| high | 2 |
| med | 4 |
| low | 9 |
| **total** | **15** |

| category | high | med | low | total |
|---|---|---|---|---|
| `unsafe-blanket` | 2 | 2 | 0 | 4 |
| `hand-loop` | 0 | 0 | 1 | 1 |
| `effects-coverage` | 0 | 0 | 1 | 1 |
| `long-function` | 0 | 2 | 4 | 6 |
| `hal-names` | 0 | 0 | 3 | 3 |

Scanner totals for this repo (line or file counts, not finding rows):

| measure | count |
|---|---|
| `.fpr` files | 11 |
| `.sol` files | 18 |
| `| effect` / `| coeffect` / `| pure` annotations | 117 |
| `| effect IO` annotations | 7 |
| `measure` lines | 35 |
| Precondition lines | 35 |
| `|>` pipeline lines | 111 |
| `error` calls | 143 |
| Bare HAL name lines | 41 |
| Headerless `.fpr` files | 7 |

## Style basis

The ideal style is taken from fprisc's own docs and from its best-written modules (`core/prelude.fpr`'s blessed list schemes, `std/list.fpr`'s measured range schemes). These pages live in [hyperswine/fprisc](https://github.com/hyperswine/fprisc):

| Source | Rule |
|---|---|
| [`docs/archive/2026-09-02-DESIGN_PATTERNS.md`](https://github.com/hyperswine/fprisc/blob/main/docs/archive/2026-09-02-DESIGN_PATTERNS.md) §5 | Recursion schemes and `\|>` wherever possible. Explicit recursion is the exception and should be justifiable on the spot. Prefer builtin composition; do not spam helpers. |
| DESIGN_PATTERNS §2–§4, §6 | Data-last argument order so values pipe; one config record with `Module.defaults`; MVU, with effects as data returned from `update`; `Str.*` over bare HAL names (D1, proposed); one spelling per operation (D2). |
| [`docs/2026-11-29-STYLE-SWEEP.md`](https://github.com/hyperswine/fprisc/blob/main/docs/2026-11-29-STYLE-SWEEP.md) | Receive loops belong on `Sys.loop`; two-arm Bool `case` becomes `if`; drop blanket `unsafe module.` headers; replace prelude aliases with std. |
| [`docs/2026-09-19-PROFILES.md`](https://github.com/hyperswine/fprisc/blob/main/docs/2026-09-19-PROFILES.md) | `unsafe base.` is the blanket marker; `profile base, effects.` turns on effects and coeffects; a file with no header is Base. |
| [`docs/2026-11-29-PRECONDITIONS-SWEEP.md`](https://github.com/hyperswine/fprisc/blob/main/docs/2026-11-29-PRECONDITIONS-SWEEP.md) | Turn argument-validation `Err` into preconditions; replace `unsafe` structural walks with `measure`. |
| [`docs/2026-12-02-SURFACE-ERGONOMICS-IMPACT-ANALYSIS.md`](https://github.com/hyperswine/fprisc/blob/main/docs/2026-12-02-SURFACE-ERGONOMICS-IMPACT-ANALYSIS.md) | Prefer measured `List.foldRange` / `mapRange` / `buildRange` (and the planned `Int.foldRange` / `Int.times`) over hand loops. |
| [`docs/2026-11-25-STDLIB-DEPRECATIONS.md`](https://github.com/hyperswine/fprisc/blob/main/docs/2026-11-25-STDLIB-DEPRECATIONS.md), `compiler/Infer/Builtins.hs:86` | Deprecated std module aliases were removed in v0.17.0. `intMax` / `intMin` are refused in new commits (Int is arbitrary-precision in v1.0). |

## Findings

Findings are grouped by category, then by severity. A category with 40 or fewer rows is shown in full; larger ones give the count and the highest-severity examples. Every count below was taken from the audit tables; nothing was invented.

### `unsafe-blanket` (4: 2 high, 2 med)

A file-level `unsafe program/module/base/extbase` header marks every binding unsafe and hides real unsafety (STYLE-SWEEP, PROFILES).

Default suggested fix: Move to `profile base, effects.` and give only the genuinely unsafe functions explicit signatures

| file:line | severity | what's wrong | suggested fix | effort |
|---|---|---|---|---|
| `editor/main.fpr:1` | high | Blanket `unsafe extbase.` marks every binding unsafe and hides real unsafety | Move to `profile base, effects.` and give only the genuinely unsafe functions explicit signatures | M |
| `qr.fpr:2` | high | Blanket `unsafe base.` marks every binding unsafe and hides real unsafety | Move to `profile base, effects.` and give only the genuinely unsafe functions explicit signatures | M |
| `swiftui/example/main.fpr:1` | med | Blanket `unsafe extbase.` marks every binding unsafe and hides real unsafety | Move to `profile base, effects.` and give only the genuinely unsafe functions explicit signatures | M |
| `swiftui/example/web.fpr:1` | med | Blanket `unsafe extbase.` marks every binding unsafe and hides real unsafety | Move to `profile base, effects.` and give only the genuinely unsafe functions explicit signatures | M |

### `hand-loop` (1: 1 low)

A hand-rolled counting loop (`i + 1` against a bound). Prefer measured `List.foldRange`/`mapRange` or the planned `Int.foldRange`.

Default suggested fix: Use `List.foldRange`/`mapRange` (measured) or the planned `Int.foldRange`

| file:line | severity | what's wrong | suggested fix | effort |
|---|---|---|---|---|
| `text.fpr:127` | low | `snake` is a hand-rolled counting loop (i + 1 against a bound) | Use `List.foldRange`/`mapRange` (measured) or the planned `Int.foldRange` | S |

### `effects-coverage` (1: 1 low)

How many files opt into `profile base, effects.` and how many effect, coeffect or pure annotations exist.

Default suggested fix: Move libraries to the effects profile and annotate effects/coeffects, narrowest first

| file:line | severity | what's wrong | suggested fix | effort |
|---|---|---|---|---|
| (repo) | low | 0 of 11 .fpr files are on `profile base, effects.`; 117 effect/coeffect/pure annotations in total | Move libraries to the effects profile and annotate effects/coeffects, narrowest first | L |

### `long-function` (6: 2 med, 4 low)

A function whose definition spans 60 lines or more.

Default suggested fix: Split into named steps / a `|>` pipeline of smaller functions

| file:line | severity | what's wrong | suggested fix | effort |
|---|---|---|---|---|
| `editor/main.fpr:76` | med | `update` spans 98 lines | Split into named steps / a `\|>` pipeline of smaller functions | M |
| `editor/main.fpr:496` | med | `perform` spans 60 lines | Split into named steps / a `\|>` pipeline of smaller functions | M |
| `tests/soak.sol:334` | low | `runCycle` spans 105 lines | Split into named steps / a `\|>` pipeline of smaller functions | M |
| `tests/sync.sol:154` | low | `stageTokens` spans 67 lines | Split into named steps / a `\|>` pipeline of smaller functions | M |
| `tests/sync.sol:282` | low | `stageCaches` spans 61 lines | Split into named steps / a `\|>` pipeline of smaller functions | M |
| `tests/workspace_api.sol:179` | low | `runSuite` spans 137 lines | Split into named steps / a `\|>` pipeline of smaller functions | M |

### `hal-names` (3: 3 low)

Bare HAL string names (`strlen`, `charAt`, `substr`, `chr`, `strcat`) instead of `Str.*` (DESIGN_PATTERNS §6 D1, proposed).

Default suggested fix: Use `Str.*` (DESIGN_PATTERNS §6 D1, proposed)

| file:line | severity | what's wrong | suggested fix | effort |
|---|---|---|---|---|
| `editor/main.fpr` | low | 10 lines use bare HAL string names (strlen/charAt/substr/chr/strcat) | Use `Str.*` (DESIGN_PATTERNS §6 D1, proposed) | S |
| `qr.fpr` | low | 23 lines use bare HAL string names (strlen/charAt/substr/chr/strcat) | Use `Str.*` (DESIGN_PATTERNS §6 D1, proposed) | S |
| `tests/sync.sol` | low | 6 lines use bare HAL string names (strlen/charAt/substr/chr/strcat) | Use `Str.*` (DESIGN_PATTERNS §6 D1, proposed) | S |

## Cross-repo items that affect this repo

- **Toolchain pin is current** (`fpr.toml` and `editor.yml` both name fprisc 0.18.0). qos's Linux SDK workflow is still on 0.17.0.
- **Effect annotations are far ahead of the profile header**: 117 annotations, 0 files on `profile base, effects.`. fprisc std is the other place annotations already exist (99), also with almost no effects-profile files.
- The `unsafe extbase.` header on `editor/main.fpr` matches grapher `native/main.fpr`.

## Suggested pre-v1 fix order

This is a suggested order only. Nothing in this pull request implements it.

1. **Replace blanket headers (M).** `editor/main.fpr` and `qr.fpr` first; SwiftUI examples next.
2. **Turn on the effects profile (L).** The annotations are already there (117); the files are not on `profile base, effects.`.
3. **Split long functions (M).** `update` (98), `perform` (60), `runCycle` (105), and the three others.
4. **Cosmetics (S).** `text.fpr:127` `snake` counting loop; 10 bare HAL lines in `editor/main.fpr`.

## What was not checked

This catalogue is a mechanical scan plus a sampled fpr 0.18.0 (`84102710`) `--editor-json` pass, and a read of the sites that scan highlighted. It is not a proof, and it is not a runtime test.

**Out of scope for every repo in the survey**

- Mac-only code paths and macOS launchers.
- Native, QEMU and hardware runtime behaviour.
- The Playground archive (652 files, counted only, not catalogued).
- Haskell sources (the fprisc compiler, neomusic, NeoProlog, simple-risc) and other non-fpr/Sol languages.
- Docs snapshots and generated store blobs under `.fpr/`.

**Limits of the scan itself**

- `duplicate-helper` counts any name defined in three or more non-test files, so sibling modules that share an API name (`open`, `stop`, `build`) inflate the total. Treat it as an upper bound.
- List-walk and counting-loop checks match code patterns (a self-recursive definition with `Nil`/`::`, or `+ 1` against a bound). They do not understand when a function is the scheme layer itself (prelude primitives are marked as such where they appeared).
- Dead-code sampling looked only at qos `programs/mods` + `std/` and terra-ii `src/`. A name used from another repo would show up as unreferenced here.
- Compiler type errors from the audit harness were discarded as unreliable (`fpr --stdcheck` still passes those std modules). Only SafetyError results from a root check of fprisc `std/` are reported, and only 53 of 86 std modules returned results in that pass.

- Swift/SwiftUI sources (other than the fpr/Sol examples already in the table) were not styled.

---

Effort key used in the tables: **S** = minutes to an hour, **M** = a focused session, **L** = a multi-PR change. Severity is scaled by file role (library and app code higher; tests, benches and examples lower).
