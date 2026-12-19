#!/bin/bash
# Run after dependencies.sh, before signing the enclosing application.
set -euo pipefail
umask 022
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
app="${1:?Expected an application bundle}"
[[ -d "$app/Contents/Resources" && ! -L "$app" && ! -L "$app/Contents" && ! -L "$app/Contents/Resources" ]]
destination="$app/Contents/Resources/Python"
[[ ! -e "$destination" && ! -L "$destination" ]] || { echo 'Python destination already exists' >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/private/tmp}/MovingPython.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
runtime="$work/runtime"
archive="$repo/.build/Python-3.12.16.tar.gz"
expected="$(awk '$1=="fetch" && $2=="Python-3.12.16.tar.gz" {print $3}' "$repo/release/dependencies.sh")"
[[ ${#expected} -eq 64 && "$(shasum -a 256 "$archive" | awk '{print $1}')" == "$expected" ]] ||
    { echo 'Missing or modified Python archive. Run release/dependencies.sh.' >&2; exit 1; }

# This standalone CPython executable links only to macOS system libraries.
# Keep the stdlib relocatable and read-only in a ZIP. No compiler metadata,
# pip, extra executables, site-packages, Tk, Tcl or untrusted symlinks.
mkdir -p "$runtime/bin" "$runtime/lib/python3.12/lib-dynload"
tar -xzf "$archive" -C "$work" python/bin/python3.12 python/lib/python3.12/
stdlib="$work/python/lib/python3.12"
[[ ! -L "$work/python/bin/python3.12" && -z "$(find "$stdlib" -type l -print -quit)" ]]
install -m 755 "$work/python/bin/python3.12" "$runtime/bin/python3"
install -m 644 "$stdlib/LICENSE.txt" "$runtime/LICENSE.txt"
# The executable includes OpenSSL. Preserve the Apache license text from
# the same archive, independently of pip, which isn't shipped with the app.
install -m 644 "$stdlib/site-packages/pip/_vendor/packaging/LICENSE.APACHE" "$runtime/Apache-2.0.txt"
cat > "$runtime/NOTICE.txt" <<'NOTICE'
CPython 3.12.16 for Apple silicon. See LICENSE.txt.
Source distribution: https://github.com/astral-sh/python-build-standalone/releases/tag/20261215
This app repackages the interpreter and selected libraries for local automation.
It omits development files, pip, GUI packages and tools.
OpenSSL 3.5.10, Copyright The OpenSSL Project Authors. See Apache-2.0.txt.
NOTICE
/usr/bin/python3 -IB - "$stdlib" "$runtime/lib/python312.zip" <<'PY'
from pathlib import Path
import sys, zipfile

root = Path(sys.argv[1])
exclude = {"site-packages", "ensurepip", "test", "tests", "idlelib", "tkinter",
           "turtledemo", "venv", "lib2to3", "pydoc_data", "_sysconfigdata__darwin_darwin.py"}
with zipfile.ZipFile(sys.argv[2], "x", compression=zipfile.ZIP_STORED) as lib:
    for file in sorted(root.rglob("*.py")):
        rel = file.relative_to(root)
        if not exclude.intersection(rel.parts):
            lib.writestr(zipfile.ZipInfo(str(rel)), file.read_bytes())
    # Tool callbacks can use -I without -B. Never create caches inside the
    # signed app, even if it is writable by the logged-in user.
    lib.writestr(zipfile.ZipInfo("sitecustomize.py"), b"import sys\nsys.dont_write_bytecode = True\n")
PY
for module in _bisect _blake2 _contextvars _datetime _heapq _json _posixsubprocess \
              _random _sha1 _sha2 _sha3 _struct binascii fcntl grp math select unicodedata zlib; do
    install -m 755 "$stdlib/lib-dynload/$module.cpython-312-darwin.so" "$runtime/lib/python3.12/lib-dynload/"
done

identity="${HOTSPOT_SIGN_ID:--}"
# An ad hoc signature has no Team ID, so hardened library validation would
# reject its own extension modules. Enforce it on release builds.
signOptions=(--timestamp=none)
if [[ -n "${HOTSPOT_INSTALLER_ID:-}" ]]; then
    [[ "$identity" != - ]] || { echo 'Release Python requires Developer ID Application' >&2; exit 1; }
    signOptions=(--options runtime --timestamp)
fi
# All code is explicitly signed before the containing app seals its resources.
for part in "$runtime/lib/python3.12/lib-dynload/"*.so "$runtime/bin/python3"; do
    lipo -verify_arch arm64 "$part"
    otool -L "$part" | awk 'NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// {print "Unexpected library:", $1; exit 1}'
    otool -l "$part" | awk '$2=="LC_RPATH" {getline; getline; if ($2!="@executable_path/../lib" && $2!="@loader_path/../..") exit 1}'
    codesign --force --sign "$identity" "${signOptions[@]}" "$part"
    codesign --verify --strict "$part"
done
[[ -z "$(find "$runtime" -type l -print -quit)" ]]
# Test the actual hook imports in isolated mode, with no user configuration.
for flags in -I -IB; do
    HOME="$work" "$runtime/bin/python3" "$flags" - "$repo/LidGuard" <<'PY'
import hashlib, pathlib, sys
prefix = pathlib.Path(sys.executable).resolve().parents[1]
assert sys.flags.isolated and sys.dont_write_bytecode
assert all(pathlib.Path(p).resolve().is_relative_to(prefix) for p in sys.path)
assert sys.version_info[:3] == (3, 12, 16)
sys.path.insert(0, sys.argv[1])
import codex_awake, codex_history, codex_sessions, codex_trust, provider_config, switch_bridge
assert switch_bridge.PY == sys.executable
assert hashlib.sha256(b"").hexdigest().startswith("e3b0c442")
# Never target an existing user's home during packaging.
home = prefix.parent / "provider-test"
home.mkdir(mode=0o700, exist_ok=True)
(home / ".codex/sessions").mkdir(parents=True, exist_ok=True)
assert codex_sessions.SessionIndex(home).scan(100000) == ("ok", {})
for tool in ("codex", "claude", "gemini", "antigravity"):
    assert provider_config.configure(home, tool, "install") == "ready"
    assert provider_config.configure(home, tool, "status") == "ready"
    assert provider_config.configure(home, tool, "uninstall") == "missing"
PY
done
mv "$runtime" "$destination"
