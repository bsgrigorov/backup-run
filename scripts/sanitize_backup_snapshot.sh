#!/usr/bin/env bash
# Redact credentials that must not live in the backup git repo (plaintext).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

BACKUP_ROOT="$(resolve_backup_root)"
DOTFILES="$BACKUP_ROOT/dotfiles"

run_python() {
  run_tool_python - "$@" <<'PY'
import json
import os
import re
import sys

backup_root = sys.argv[1]
dotfiles = os.path.join(backup_root, "dotfiles")

REDACT = "REDACTED-BACKUP-SNAPSHOT"


def redact_postman(path: str) -> bool:
    if not os.path.isfile(path):
        return False
    with open(path, encoding="utf-8") as f:
        data = json.load(f)

    changed = False
    token_keys = {"access_token", "multiLoginToken", "refresh_token", "token"}

    def walk(obj):
        nonlocal changed
        if isinstance(obj, dict):
            for key in list(obj):
                if key in token_keys and obj[key] != REDACT:
                    obj[key] = REDACT
                    changed = True
                else:
                    walk(obj[key])
            if "raw" in obj and isinstance(obj["raw"], str):
                try:
                    inner = json.loads(obj["raw"])
                    walk(inner)
                    obj["raw"] = json.dumps(inner, separators=(",", ":"))
                except json.JSONDecodeError:
                    pass
        elif isinstance(obj, list):
            for item in obj:
                walk(item)

    walk(data)
    if changed:
        with open(path, "w", encoding="utf-8") as f:
            json.dump(data, f, separators=(",", ":"))
    return changed


def redact_kube(path: str) -> bool:
    if not os.path.isfile(path):
        return False
    with open(path, encoding="utf-8") as f:
        text = f.read()
    cred_keys = (
        "client-key-data",
        "client-certificate-data",
        "token",
        "password",
        "auth-provider",
    )
    lines = text.splitlines(keepends=True)
    out: list[str] = []
    skip_indent: int | None = None
    changed = False
    for line in lines:
        stripped = line.lstrip()
        indent = len(line) - len(stripped)
        if skip_indent is not None:
            if stripped and not stripped[0].isspace() and indent <= skip_indent:
                skip_indent = None
            else:
                changed = True
                continue
        matched = False
        for key in cred_keys:
            if stripped.startswith(f"{key}:"):
                out.append(" " * indent + f"# {key}: removed by sanitize_backup_snapshot.sh\n")
                skip_indent = indent
                changed = True
                matched = True
                break
        if not matched:
            out.append(line)
    if changed:
        with open(path, "w", encoding="utf-8") as f:
            f.write("".join(out))
    return changed


def redact_context7_text(path: str) -> bool:
    if not os.path.isfile(path):
        return False
    with open(path, encoding="utf-8") as f:
        text = f.read()
    new = re.sub(
        r'(CONTEXT7_API_KEY\s*[=:]\s*)"ctx7sk-[^"]+"',
        r'\1"${CONTEXT7_API_KEY}"',
        text,
    )
    new = re.sub(
        r'("CONTEXT7_API_KEY"\s*:\s*)"ctx7sk-[^"]+"',
        r'\1"${CONTEXT7_API_KEY}"',
        new,
    )
    if new == text:
        return False
    with open(path, "w", encoding="utf-8") as f:
        f.write(new)
    return True


any_change = False
postman = os.path.join(backup_root, "configs/postman/storage/userPartitionData.json")
if redact_postman(postman):
    any_change = True
    print("sanitize: postman userPartitionData.json")

kube = os.path.join(dotfiles, ".kube/config")
if redact_kube(kube):
    any_change = True
    print("sanitize: dotfiles/.kube/config")

for rel in (".codex/config.toml", ".claude.json"):
    p = os.path.join(dotfiles, rel)
    if redact_context7_text(p):
        any_change = True
        print(f"sanitize: dotfiles/{rel}")

if not any_change:
    print("sanitize: nothing to redact")
PY
}

run_python "$BACKUP_ROOT"