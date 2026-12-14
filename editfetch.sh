#!/usr/bin/env bash
# Copyright (c) 2026 Mohamed Ibrahim
# Licensed under the MIT License.
# See the LICENSE file in the project root for full license text.
set -Eeuo pipefail

APP_NAME="Fastfetch Logo Editor"
MIN_VERSION="2.7.0"
UNDO_LABEL="Undo last change"

SYS_DIR="/etc/fastfetch"
SYS_LOGO="$SYS_DIR/custom-logo.txt"
SYS_CONFIG="$SYS_DIR/config.jsonc"
PERSIST_DIR="/usr/share/fastfetch-logo-editor"
SYS_HIST="/var/lib/fastfetch-logo-editor/history"

WORK_DIR="$(mktemp -d)"
PROGRESS_PID=""
PICKED_COLOR=""

cleanup() {
    if [[ -n "$PROGRESS_PID" ]]; then
        kill "$PROGRESS_PID" 2>/dev/null || true
    fi
    if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
        rm -rf -- "$WORK_DIR"
    fi
}
trap cleanup EXIT

chmod 0755 "$WORK_DIR"

has_gui() {
    command -v zenity >/dev/null 2>&1 && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]
}

show_error() {
    if has_gui; then
        zenity --error --title="$APP_NAME" --width=480 --text="$1" 2>/dev/null || true
    else
        printf 'Error: %b\n' "$1" >&2
    fi
    exit 1
}

show_info() {
    if has_gui; then
        zenity --info --title="$APP_NAME" --width=480 --text="$1" 2>/dev/null || true
    else
        printf '%b\n' "$1"
    fi
}

ask_yes_no() {
    local message="$1"
    local answer
    if has_gui; then
        zenity --question --title="$APP_NAME" --width=480 --ok-label="Yes" --cancel-label="No" --text="$message" 2>/dev/null
        return $?
    fi
    if [[ -t 0 ]]; then
        printf '%b [y/N] ' "$message" >&2
        read -r answer || return 1
        [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]
        return $?
    fi
    printf 'Error: %b\n' "$message" >&2
    return 1
}

run_root() {
    if (( EUID == 0 )); then
        "$@"
    elif command -v pkexec >/dev/null 2>&1; then
        pkexec "$@"
    elif [[ -t 0 ]] && command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        return 127
    fi
}

start_progress() {
    if has_gui; then
        local fifo="$WORK_DIR/progress.fifo"
        mkfifo "$fifo"
        zenity --progress --pulsate --no-cancel --auto-close --title="$APP_NAME" --width=420 --text="$1" < "$fifo" 2>/dev/null &
        PROGRESS_PID=$!
        exec 9> "$fifo"
    fi
}

stop_progress() {
    if [[ -n "$PROGRESS_PID" ]]; then
        exec 9>&- 2>/dev/null || true
        kill "$PROGRESS_PID" 2>/dev/null || true
        PROGRESS_PID=""
    fi
}

fastfetch_version() {
    local v
    v="$(fastfetch --version-raw 2>/dev/null | head -n 1 || true)"
    if [[ -z "$v" ]]; then
        v="$(fastfetch --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -n 1 || true)"
    fi
    printf '%s' "$v"
}

version_ok() {
    local v
    command -v fastfetch >/dev/null 2>&1 || return 1
    v="$(fastfetch_version)"
    [[ -n "$v" ]] || return 1
    [[ "$(printf '%s\n%s\n' "$MIN_VERSION" "$v" | sort -V | head -n 1)" == "$MIN_VERSION" ]]
}

detect_missing() {
    MISSING_NAMES=()
    NEED_FASTFETCH=0
    NEED_ZENITY=0
    NEED_PKEXEC=0
    NEED_PYTHON=0
    if ! version_ok; then
        NEED_FASTFETCH=1
        MISSING_NAMES+=("fastfetch $MIN_VERSION or newer")
    fi
    if ! command -v zenity >/dev/null 2>&1; then
        NEED_ZENITY=1
        MISSING_NAMES+=("zenity")
    fi
    if ! command -v pkexec >/dev/null 2>&1; then
        NEED_PKEXEC=1
        MISSING_NAMES+=("pkexec")
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        NEED_PYTHON=1
        MISSING_NAMES+=("python3")
    fi
}

install_requirements() {
    local pkgs=()
    local cmd=""
    local pkexec_pkg="polkit"
    local python_pkg="python3"
    local manager=""

    if command -v apt-get >/dev/null 2>&1; then
        manager="apt"
        if apt-cache show pkexec >/dev/null 2>&1; then
            pkexec_pkg="pkexec"
        else
            pkexec_pkg="policykit-1"
        fi
    elif command -v dnf >/dev/null 2>&1; then
        manager="dnf"
    elif command -v pacman >/dev/null 2>&1; then
        manager="pacman"
        python_pkg="python"
    elif command -v zypper >/dev/null 2>&1; then
        manager="zypper"
    elif command -v apk >/dev/null 2>&1; then
        manager="apk"
    elif command -v xbps-install >/dev/null 2>&1; then
        manager="xbps"
    else
        return 2
    fi

    if (( NEED_FASTFETCH )); then pkgs+=("fastfetch"); fi
    if (( NEED_ZENITY )); then pkgs+=("zenity"); fi
    if (( NEED_PKEXEC )); then pkgs+=("$pkexec_pkg"); fi
    if (( NEED_PYTHON )); then pkgs+=("$python_pkg"); fi

    case "$manager" in
        apt) cmd="apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y ${pkgs[*]}" ;;
        dnf) cmd="dnf install -y ${pkgs[*]}" ;;
        pacman) cmd="pacman -S --noconfirm --needed ${pkgs[*]}" ;;
        zypper) cmd="zypper --non-interactive install ${pkgs[*]}" ;;
        apk) cmd="apk add ${pkgs[*]}" ;;
        xbps) cmd="xbps-install -Sy ${pkgs[*]}" ;;
    esac

    start_progress "Installing: ${MISSING_NAMES[*]}"
    local rc=0
    run_root /bin/sh -c "$cmd" >"$WORK_DIR/install.log" 2>&1 || rc=$?
    stop_progress
    return "$rc"
}

preflight() {
    local list rc

    detect_missing
    if (( ${#MISSING_NAMES[@]} == 0 )); then
        return 0
    fi

    list="$(printf '%s\n' "${MISSING_NAMES[@]}" | sed 's/^/  - /')"
    if ! ask_yes_no "This tool needs the following to work:\n\n$list\n\nThey must be installed first. Do you want me to install them for you?"; then
        exit 0
    fi

    rc=0
    install_requirements || rc=$?
    if (( rc == 2 )); then
        show_error "No supported package manager was found. Please install manually:\n\n$list"
    elif (( rc != 0 )); then
        show_error "The installation failed or was cancelled.\n\n$(tail -n 6 "$WORK_DIR/install.log" 2>/dev/null || true)"
    fi

    detect_missing
    if (( ${#MISSING_NAMES[@]} )); then
        list="$(printf '%s\n' "${MISSING_NAMES[@]}" | sed 's/^/  - /')"
        if (( NEED_FASTFETCH )) && command -v fastfetch >/dev/null 2>&1; then
            show_error "Your package manager only offers fastfetch $(fastfetch_version).\nVersion $MIN_VERSION or newer is required.\nDownload a newer release from https://github.com/fastfetch-cli/fastfetch/releases and run this tool again."
        fi
        show_error "These requirements are still missing:\n\n$list"
    fi
}

EDIT_PY="$WORK_DIR/edit.py"
NORM_PY="$WORK_DIR/normalize.py"
HELPER="$WORK_DIR/helper.sh"
RESTORE_SH="$WORK_DIR/restore.sh"
RESTORE_UNIT="$WORK_DIR/fastfetch-logo-restore.service"
DEFAULT_CONFIG="$WORK_DIR/default.jsonc"
TEST_CONFIG="$WORK_DIR/test.jsonc"
DRAFT_FILE="$WORK_DIR/draft.txt"
EDITED_FILE="$WORK_DIR/edited-logo.txt"
STAGED_LOGO="$WORK_DIR/staged-logo.txt"

write_embedded_files() {
cat > "$EDIT_PY" <<'PY'
import json
import pathlib
import sys

source_path, output_path, logo_type, logo_path, color, top = sys.argv[1:]
text = pathlib.Path(source_path).read_text(encoding="utf-8-sig")


def skip_trivia(s: str, i: int) -> int:
    n = len(s)
    while i < n:
        if s[i].isspace():
            i += 1
        elif s.startswith("//", i):
            newline = s.find("\n", i + 2)
            i = n if newline == -1 else newline + 1
        elif s.startswith("/*", i):
            end = s.find("*/", i + 2)
            if end == -1:
                raise ValueError("Unterminated block comment in config.jsonc")
            i = end + 2
        else:
            break
    return i


def skip_string(s: str, i: int) -> int:
    if i >= len(s) or s[i] != '"':
        raise ValueError("Expected a double-quoted JSON key/string")
    i += 1
    while i < len(s):
        if s[i] == "\\":
            i += 2
        elif s[i] == '"':
            return i + 1
        else:
            i += 1
    raise ValueError("Unterminated string in config.jsonc")


def skip_value(s: str, i: int) -> int:
    i = skip_trivia(s, i)
    if i >= len(s):
        raise ValueError("Missing value in config.jsonc")

    if s[i] == '"':
        return skip_string(s, i)

    if s[i] in "[{":
        stack = ["}" if s[i] == "{" else "]"]
        i += 1
        while i < len(s) and stack:
            if s[i].isspace():
                i += 1
            elif s.startswith("//", i):
                newline = s.find("\n", i + 2)
                i = len(s) if newline == -1 else newline + 1
            elif s.startswith("/*", i):
                end = s.find("*/", i + 2)
                if end == -1:
                    raise ValueError("Unterminated block comment in config.jsonc")
                i = end + 2
            elif s[i] == '"':
                i = skip_string(s, i)
            elif s[i] == "{":
                stack.append("}")
                i += 1
            elif s[i] == "[":
                stack.append("]")
                i += 1
            elif s[i] in "}]":
                if s[i] != stack[-1]:
                    raise ValueError("Mismatched brackets in config.jsonc")
                stack.pop()
                i += 1
            else:
                i += 1
        if stack:
            raise ValueError("Unclosed object/array in config.jsonc")
        return i

    start = i
    while i < len(s):
        if s[i] in ",}]" or s[i].isspace() or s.startswith("//", i) or s.startswith("/*", i):
            break
        i += 1
    if i == start:
        raise ValueError("Invalid value in config.jsonc")
    return i


i = skip_trivia(text, 0)
if i >= len(text) or text[i] != "{":
    raise ValueError("The Fastfetch config root must be a JSON object")
root_open = i

i = skip_trivia(text, i + 1)
root_has_members = False
logo_spans = []

while i < len(text) and text[i] != "}":
    if text[i] != '"':
        raise ValueError("Unsupported JSONC key syntax; expected double-quoted keys")
    key_end = skip_string(text, i)
    key = json.loads(text[i:key_end])
    i = skip_trivia(text, key_end)
    if i >= len(text) or text[i] != ":":
        raise ValueError("Expected ':' after a config key")
    value_start = skip_trivia(text, i + 1)
    value_end = skip_value(text, value_start)
    root_has_members = True
    if key == "logo":
        logo_spans.append((value_start, value_end))
    i = skip_trivia(text, value_end)
    if i < len(text) and text[i] == ",":
        i = skip_trivia(text, i + 1)
        if i < len(text) and text[i] == "}":
            break
    elif i < len(text) and text[i] == "}":
        break
    else:
        raise ValueError("Expected ',' or '}' after a config value")

if i >= len(text) or text[i] != "}":
    raise ValueError("Could not find the end of the Fastfetch config object")
if len(logo_spans) > 1:
    raise ValueError("The config contains more than one top-level 'logo' key; refusing an ambiguous edit")

logo = {
    "type": logo_type,
    "source": logo_path,
    "padding": {"top": int(top or 0), "left": 1, "right": 4},
}
if color:
    logo["color"] = {"1": color}
logo_json = json.dumps(logo, ensure_ascii=False, separators=(", ", ": "))

if logo_spans:
    start, end = logo_spans[0]
    result = text[:start] + logo_json + text[end:]
else:
    addition = '\n  "logo": ' + logo_json
    if root_has_members:
        addition += ","
    result = text[:root_open + 1] + addition + text[root_open + 1:]

pathlib.Path(output_path).write_text(result, encoding="utf-8")
PY

cat > "$NORM_PY" <<'PY'
import re
import sys
import unicodedata

source_path, output_path, colored = sys.argv[1:]
text = open(source_path, encoding="utf-8", errors="replace").read()
text = text.replace("\r\n", "\n").replace("\r", "\n")
text = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", text)
text = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", "", text)
text = text.expandtabs(4)
lines = [line.rstrip() for line in text.split("\n")]
while lines and not lines[0]:
    lines.pop(0)
while lines and not lines[-1]:
    lines.pop()
if not lines:
    sys.exit(2)

indent = min(len(line) - len(line.lstrip(" ")) for line in lines if line)
lines = [line[indent:] if line else line for line in lines]


def display_width(s):
    total = 0
    for ch in s:
        if unicodedata.combining(ch):
            continue
        total += 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1
    return total


width = max(display_width(line) for line in lines)
out = []
for line in lines:
    if colored == "1" and line:
        out.append("$1" + line.replace("$", "$$"))
    else:
        out.append(line)

with open(output_path, "w", encoding="utf-8") as handle:
    handle.write("\n".join(out) + "\n")

print(width, len(lines))
PY

cat > "$HELPER" <<'HELPER'
#!/usr/bin/env bash
set -Eeuo pipefail

CMD="$1"
shift

SYS_DIR="/etc/fastfetch"
SYS_LOGO="$SYS_DIR/custom-logo.txt"
SYS_CFG="$SYS_DIR/config.jsonc"
SKEL_DIR="/etc/skel/.config/fastfetch"
SKEL_CFG="$SKEL_DIR/config.jsonc"
PERSIST_DIR="/usr/share/fastfetch-logo-editor"
LIB_DIR="/usr/lib/fastfetch-logo-editor"
UNIT_FILE="/etc/systemd/system/fastfetch-logo-restore.service"
SYS_HIST="/var/lib/fastfetch-logo-editor/history"
KEEP=50

SNAP=""
WORK=""
LOGO_TYPE=""
COLOR=""
TOP="0"
USER_CFGS=()

snap_begin() {
    mkdir -p -- "$SYS_HIST"
    chmod 0755 "$SYS_HIST"
    SNAP="$SYS_HIST/$(date +%Y%m%d-%H%M%S-%N)"
    mkdir -p -- "$SNAP/files"
    : > "$SNAP/absent"
    printf '%s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" > "$SNAP/info"
}

snap_add() {
    local path="$1"
    if [[ -e "$path" || -L "$path" ]]; then
        cp -a --parents -- "$path" "$SNAP/files"
    else
        printf '%s\n' "$path" >> "$SNAP/absent"
    fi
}

snap_restore() {
    local snap="$1"
    local rel path
    if [[ -d "$snap/files" ]]; then
        while IFS= read -r -d '' rel; do
            rel="${rel#./}"
            path="/$rel"
            mkdir -p -- "$(dirname -- "$path")"
            cp -a -- "$snap/files/$rel" "$path"
        done < <(cd "$snap/files" && find . \( -type f -o -type l \) -print0)
    fi
    while IFS= read -r path || [[ -n "$path" ]]; do
        if [[ -n "$path" ]]; then
            rm -f -- "$path"
        fi
    done < "$snap/absent"
}

prune() {
    local all=()
    mapfile -t all < <(ls -1 "$SYS_HIST" 2>/dev/null | sort)
    while (( ${#all[@]} > KEEP )); do
        rm -rf -- "$SYS_HIST/${all[0]}"
        all=("${all[@]:1}")
    done
}

apply_file() {
    local src="$1"
    local dest="$2"
    local tmp
    tmp="$(mktemp "$(dirname -- "$dest")/.fflogo.XXXXXX")"
    if ! python3 "$WORK/edit.py" "$src" "$tmp" "$LOGO_TYPE" "$SYS_LOGO" "$COLOR" "$TOP" 2>&1; then
        rm -f -- "$tmp"
        return 1
    fi
    if [[ -e "$dest" ]]; then
        chmod --reference="$dest" "$tmp"
        chown --reference="$dest" "$tmp" 2>/dev/null || true
    else
        chmod 0644 "$tmp"
    fi
    mv -f -- "$tmp" "$dest"
}

collect_users() {
    local name uid home shell cfg
    USER_CFGS=()
    while IFS=: read -r name _ uid _ _ home shell; do
        (( uid >= 1000 && uid < 60000 )) || continue
        case "$shell" in
            */nologin|*/false) continue ;;
        esac
        cfg="$home/.config/fastfetch/config.jsonc"
        if [[ -f "$cfg" ]]; then
            USER_CFGS+=("$cfg")
        fi
    done < <(getent passwd)
}

do_apply() {
    local src cfg
    install -d -m 0755 "$SYS_DIR" "$SKEL_DIR" "$PERSIST_DIR" "$LIB_DIR" || return 1

    install -m 0644 "$WORK/staged-logo.txt" "$SYS_LOGO" || return 1
    if [[ -f "$SYS_CFG" ]]; then
        src="$SYS_CFG"
    else
        src="$WORK/default.jsonc"
    fi
    apply_file "$src" "$SYS_CFG" || return 1
    echo "System logo: $SYS_LOGO"
    echo "System config: $SYS_CFG"

    if [[ -f "$SKEL_CFG" ]]; then
        src="$SKEL_CFG"
    else
        src="$SYS_CFG"
    fi
    apply_file "$src" "$SKEL_CFG" || return 1
    echo "New users template: $SKEL_CFG"

    for cfg in "${USER_CFGS[@]}"; do
        if apply_file "$cfg" "$cfg"; then
            echo "Updated user config: $cfg"
        else
            echo "Skipped (unsupported config): $cfg"
        fi
    done

    install -m 0644 "$WORK/staged-logo.txt" "$PERSIST_DIR/logo.txt" || return 1
    printf 'LOGO_TYPE=%q\nCOLOR=%q\nTOP=%q\n' "$LOGO_TYPE" "$COLOR" "$TOP" > "$PERSIST_DIR/meta" || return 1
    chmod 0644 "$PERSIST_DIR/meta"
    install -m 0644 "$WORK/edit.py" "$LIB_DIR/edit.py" || return 1
    install -m 0755 "$WORK/restore.sh" "$LIB_DIR/restore.sh" || return 1
    if [[ -d /etc/systemd/system ]]; then
        install -m 0644 "$WORK/fastfetch-logo-restore.service" "$UNIT_FILE" || return 1
        if command -v systemctl >/dev/null 2>&1; then
            systemctl enable fastfetch-logo-restore.service >/dev/null 2>&1 || true
        fi
    fi
    echo "Remaster-safe copy: $PERSIST_DIR"
    return 0
}

cmd_apply() {
    local cfg
    WORK="$1"
    LOGO_TYPE="$2"
    COLOR="$3"
    TOP="$4"

    collect_users
    snap_begin "logo applied"
    snap_add "$SYS_LOGO"
    snap_add "$SYS_CFG"
    snap_add "$SKEL_CFG"
    snap_add "$PERSIST_DIR/logo.txt"
    snap_add "$PERSIST_DIR/meta"
    for cfg in "${USER_CFGS[@]}"; do
        snap_add "$cfg"
    done

    if ! do_apply; then
        snap_restore "$SNAP"
        rm -rf -- "$SNAP"
        echo "Installation failed. Everything was rolled back."
        exit 1
    fi
    prune
}

cmd_undo() {
    local count="$1"
    local all=()
    local total k snap

    mapfile -t all < <(ls -1 "$SYS_HIST" 2>/dev/null | sort -r)
    total=${#all[@]}
    if (( total == 0 )); then
        echo "Nothing to undo."
        exit 1
    fi

    for (( k = 0; k < count && k < total; k++ )); do
        snap="$SYS_HIST/${all[$k]}"
        echo "Reverted: $(cat "$snap/info")"
        snap_restore "$snap"
        rm -rf -- "$snap"
    done
}

case "$CMD" in
    apply) cmd_apply "$@" ;;
    undo) cmd_undo "$@" ;;
    *) echo "Unknown command: $CMD"; exit 2 ;;
esac
HELPER

cat > "$RESTORE_SH" <<'RESTORE'
#!/usr/bin/env bash
set -Eeuo pipefail

STATE="/usr/share/fastfetch-logo-editor"
LIB="/usr/lib/fastfetch-logo-editor"
SYS_DIR="/etc/fastfetch"
SYS_LOGO="$SYS_DIR/custom-logo.txt"
SYS_CFG="$SYS_DIR/config.jsonc"
SKEL_CFG="/etc/skel/.config/fastfetch/config.jsonc"

if [[ ! -s "$STATE/logo.txt" || ! -f "$STATE/meta" || ! -f "$LIB/edit.py" ]]; then
    exit 0
fi

LOGO_TYPE="file-raw"
COLOR=""
TOP="0"
source "$STATE/meta"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
printf '{\n}\n' > "$WORK/empty.jsonc"

ensure_cfg() {
    local dest="$1"
    local src tmp
    if [[ -f "$dest" ]] && grep -qF "$SYS_LOGO" "$dest"; then
        return 0
    fi
    install -d -m 0755 "$(dirname -- "$dest")"
    if [[ -f "$dest" ]]; then
        src="$dest"
    else
        src="$WORK/empty.jsonc"
    fi
    tmp="$(mktemp "$(dirname -- "$dest")/.fflogo.XXXXXX")"
    if ! python3 "$LIB/edit.py" "$src" "$tmp" "$LOGO_TYPE" "$SYS_LOGO" "$COLOR" "$TOP"; then
        rm -f -- "$tmp"
        return 1
    fi
    chmod 0644 "$tmp"
    mv -f -- "$tmp" "$dest"
}

install -d -m 0755 "$SYS_DIR"
if ! cmp -s "$STATE/logo.txt" "$SYS_LOGO" 2>/dev/null; then
    install -m 0644 "$STATE/logo.txt" "$SYS_LOGO"
fi
ensure_cfg "$SYS_CFG" || true
ensure_cfg "$SKEL_CFG" || true
exit 0
RESTORE

cat > "$RESTORE_UNIT" <<'UNIT'
[Unit]
Description=Restore the distro Fastfetch logo
ConditionPathExists=/usr/share/fastfetch-logo-editor/logo.txt
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/usr/lib/fastfetch-logo-editor/restore.sh

[Install]
WantedBy=multi-user.target
UNIT

printf '{\n  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json"\n}\n' > "$DEFAULT_CONFIG"
chmod 0644 "$EDIT_PY" "$NORM_PY" "$HELPER" "$RESTORE_SH" "$RESTORE_UNIT" "$DEFAULT_CONFIG"
}

history_count() {
    find "$SYS_HIST" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l
}

undo_last() {
    local out
    if ! out="$(run_root /bin/bash "$HELPER" undo 1 2>&1)"; then
        show_error "The undo failed or was cancelled.\n\n$(printf '%s' "$out" | tail -n 6)"
    fi
    show_info "The previous state was restored.\n\n$out"
}

logo_editor() {
    local args=()
    local rc=0
    local info
    local previous="$PERSIST_DIR/logo.txt"

    if [[ -s "$previous" ]]; then
        if grep -q '^\$1' "$previous"; then
            sed -e 's/^\$1//' -e 's/\$\$/$/g' "$previous" > "$DRAFT_FILE"
        else
            cp -- "$previous" "$DRAFT_FILE"
        fi
    else
        : > "$DRAFT_FILE"
    fi

    args=(--text-info --title="$APP_NAME - type or paste your ASCII logo" --width=780 --height=580 --editable --font="Monospace 11" --ok-label="Next" --cancel-label="Close" --filename="$DRAFT_FILE")
    if (( $(history_count) > 0 )); then
        args+=(--extra-button="$UNDO_LABEL")
    fi

    zenity "${args[@]}" > "$EDITED_FILE" 2>/dev/null || rc=$?

    if (( rc != 0 )); then
        if [[ "$(cat "$EDITED_FILE" 2>/dev/null)" == "$UNDO_LABEL" ]]; then
            info="$(cat "$SYS_HIST/$(ls -1 "$SYS_HIST" | sort | tail -n 1)/info" 2>/dev/null || true)"
            if ask_yes_no "Undo the last change?\n\n$info"; then
                undo_last
            fi
        fi
        exit 0
    fi
}

pick_color() {
    local raw r g b
    PICKED_COLOR=""
    raw="$(zenity --color-selection --title="Pick the logo color  (Cancel keeps terminal colors)" --color="#F54927" 2>/dev/null)" || return 0
    if [[ "$raw" =~ rgba?\(([0-9]+),([0-9]+),([0-9]+) ]]; then
        r="${BASH_REMATCH[1]}"
        g="${BASH_REMATCH[2]}"
        b="${BASH_REMATCH[3]}"
        PICKED_COLOR="$(printf '#%02X%02X%02X' "$r" "$g" "$b")"
    elif [[ "$raw" =~ ^#([[:xdigit:]]{6}) ]]; then
        PICKED_COLOR="#${BASH_REMATCH[1]^^}"
    fi
    return 0
}

main() {
    local info_lines top size width height logo_type warn color_text confirm_text out result measure_src

    preflight
    write_embedded_files
    logo_editor

    if ! size="$(python3 "$NORM_PY" "$EDITED_FILE" "$WORK_DIR/normalized.txt" 0 2>/dev/null)"; then
        show_error "The logo is empty. Enter at least one visible character and try again."
    fi

    pick_color

    if [[ -n "$PICKED_COLOR" ]]; then
        logo_type="file"
        color_text="$PICKED_COLOR"
        size="$(python3 "$NORM_PY" "$EDITED_FILE" "$STAGED_LOGO" 1)"
    else
        logo_type="file-raw"
        color_text="Terminal default"
        size="$(python3 "$NORM_PY" "$EDITED_FILE" "$STAGED_LOGO" 0)"
    fi
    width="${size% *}"
    height="${size#* }"

    measure_src="$DEFAULT_CONFIG"
    if [[ -f "$SYS_CONFIG" ]]; then
        measure_src="$SYS_CONFIG"
    fi
    info_lines="$(NO_COLOR=1 fastfetch --config "$measure_src" --logo-type none </dev/null 2>/dev/null | wc -l || true)"
    info_lines="${info_lines//[^0-9]/}"
    info_lines="${info_lines:-0}"

    top=0
    if (( info_lines > height )); then
        top=$(( (info_lines - height) / 2 ))
    fi
    if (( top > 8 )); then
        top=8
    fi

    warn=""
    if (( width > 48 )); then
        warn="\n\nNote: the logo is wide (over 48 columns). It may look cramped in small terminals."
    fi
    if (( height > 32 )); then
        warn="$warn\n\nNote: the logo is tall (over 32 lines). Consider a smaller one."
    fi

    if ! out="$(python3 "$EDIT_PY" "$measure_src" "$TEST_CONFIG" "$logo_type" "$STAGED_LOGO" "$PICKED_COLOR" "$top" 2>&1)"; then
        show_error "Could not prepare the configuration. Nothing was changed.\n\n$(printf '%s' "$out" | tail -n 3)"
    fi
    if ! fastfetch --config "$TEST_CONFIG" </dev/null >"$WORK_DIR/test.out" 2>"$WORK_DIR/test.err"; then
        show_error "Fastfetch rejected the new configuration. Nothing was changed.\n\n$(head -n 8 "$WORK_DIR/test.err" 2>/dev/null || true)"
    fi

    confirm_text="Are you sure you want to apply this logo to the whole distro?\n\nSize: $width x $height  (columns x lines)\nColor: $color_text\nVertical alignment: centered next to the system info$warn\n\nIt affects all users and is kept when you remaster. You can undo it afterwards."

    if ! ask_yes_no "$confirm_text"; then
        exit 0
    fi

    if ! out="$(run_root /bin/bash "$HELPER" apply "$WORK_DIR" "$logo_type" "$PICKED_COLOR" "$top" 2>&1)"; then
        show_error "The installation failed or was cancelled.\n\n$(printf '%s' "$out" | tail -n 6)"
    fi

    result="$(zenity --info --title="$APP_NAME" --width=520 --ok-label="Done" --extra-button="Undo" --text="The logo is now part of the distro.\n\nRun 'fastfetch' in a terminal to see it." 2>/dev/null || true)"
    if [[ "$result" == "Undo" ]]; then
        undo_last
    fi
}

main
exit 0
