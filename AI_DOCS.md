# AI Context — Fastfetch Logo Editor

Read this fully before touching `editfetch.sh`. Human docs: `DEV_DOCS/`.

## What this project is
A single Bash script (`editfetch.sh`) with a Zenity GUI that replaces the
distro's Fastfetch ASCII logo **system-wide** (all users + `/etc/skel`),
optionally colors it, keeps it across remasters, and supports undo.

## Stack & platform
- Bash 4.2+ (`set -Eeuo pipefail`), Python 3.8+, Zenity, pkexec/sudo
- Linux only (uses systemd, `/etc/skel`, `sort -V`)
- fastfetch >= 2.7.0 required

## Structure of `editfetch.sh`
- Top: constants, traps, UI helpers (`show_error`, `ask_yes_no`, …)
- `run_root` — the **only** escalation point (root → pkexec → sudo)
- `preflight` — detects + optionally installs deps
- `write_embedded_files` — emits 4 helpers to `$WORK_DIR` via `<<'PY'` heredocs
- `main` — orchestration: editor → color → normalize → validate → confirm → apply → optional undo

## Embedded files (do not break these)
- `edit.py` — **surgical JSONC patcher**. Scans byte-by-byte, replaces only
  the top-level `"logo"` value span. **Never replace with `json.load/dump`** —
  it destroys comments/formatting. Refuses duplicate `logo` keys.
- `normalize.py` — strips ANSI/tabs, measures display width. If `colored=1`,
  prefixes lines with `$1` and escapes `$`→`$$`. Exit 2 = empty logo.
- `helper.sh` — **privileged backend**. `apply` snapshots every touched file
  to `/var/lib/fastfetch-logo-editor/history/<ts>/`, applies, rolls back on
  failure. `undo N` restores last N snapshots. `KEEP=50`.
- `restore.sh` — boot-time idempotent restorer for remastered ISOs.
- `fastfetch-logo-restore.service` — systemd unit wrapping `restore.sh`.

## Frozen contracts (changing these breaks the tool)
1. **Logo types:** `file-raw` (no color) vs `file` (color, `$1` markers).
   Color changes must update `normalize.py` **and** `edit.py` **and** `meta`
   **and** `restore.sh` together.
2. **`meta` format:** `LOGO_TYPE=%q\nCOLOR=%q\nTOP=%q` — sourced by `restore.sh`.
3. **Marker scheme:** `$1` prefix / `$$` escape in `normalize.py` is reversed
   by `sed` in `logo_editor`. Both sides must change together.
4. **Atomic writes:** tempfile in same dir + `mv`; preserve `chmod/chown --reference`.
5. **Rollback:** every file written by `do_apply` MUST have a matching
   `snap_add` in `cmd_apply`. Missing one makes undo lossy.
6. **Privilege order:** pkexec before sudo (GUI has no TTY).

## Filesystem paths (frozen)
- `/etc/fastfetch/{custom-logo.txt,config.jsonc}` — system
- `/etc/skel/.config/fastfetch/config.jsonc` — new users
- `~/.config/fastfetch/config.jsonc` — existing users (UID 1000–59999, valid shell)
- `/usr/share/fastfetch-logo-editor/{logo.txt,meta}` — remaster-safe copy
- `/usr/lib/fastfetch-logo-editor/{edit.py,restore.sh}` — runtime helpers
- `/var/lib/fastfetch-logo-editor/history/` — snapshots (≤50)

## Forbidden
- Replacing `edit.py` with a JSON library.
- Removing `set -Eeuo pipefail`.
- Renaming `meta` keys or `UNDO_LABEL`.
- Using sudo before pkexec in GUI context.
- Skipping `snap_add` for newly written files.
- Assuming `sort -V` exists off-Linux (document, don't switch).
- Reordering `preflight` before `write_embedded_files`.

## Allowed patterns
- New embedded file: heredoc → `chmod` → `snap_add` → install in `do_apply`
  → add to `restore.sh` if boot-relevant.
- New CLI flag: parse before `main`, keep GUI path default.
- New package manager: extend `install_requirements` `case`.
- New warning threshold: extend `main()` `warn` block.

## Known gaps (do not silently "fix" — ask)
- No `--help` / `--version` / `--undo` CLI flags.
- `chmod 0755 "$WORK_DIR"` right after `mktemp -d` (default 0700) — likely
  unnecessary; investigate intent.
- `collect_users` skips users without a `config.jsonc`.
- pkexec from GUI fails on some desktops with no fallback dialog.
- `KEEP=50` hardcoded, no env override.
- No `--dry-run`.

## Where to change X
| Goal | File | Symbol |
|------|------|--------|
| Min fastfetch version | `editfetch.sh` | `MIN_VERSION` |
| Undo button label | `editfetch.sh` | `UNDO_LABEL` |
| Default color | `editfetch.sh` | `pick_color` `--color=` |
| Padding | `edit.py` | `logo = {...}` |
| Width/height warnings | `editfetch.sh` | `main()` `width > 48` |
| Snapshot retention | `helper.sh` | `KEEP` |

## Before submitting any change
1. `bash -n editfetch.sh`
2. Extract + `python3 -m py_compile` each embedded `.py`
3. Test `edit.py` on: `{}`, config with existing `logo`, config with duplicate `logo` (must fail)
4. Test `normalize.py` on: normal text, empty (exit 2), colored mode
5. Run `helper.sh apply` then `helper.sh undo 1` in a throwaway container
6. Run `restore.sh` twice — must be idempotent
7. Update this file if any contract changed