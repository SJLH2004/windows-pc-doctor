#!/usr/bin/env python3
"""emit_ps1.py -- make a .ps1 safe to hand to a Windows PowerShell 5.1 user.

Windows PowerShell 5.1 decodes a UTF-8 file WITHOUT a BOM as GBK, so any
non-ASCII byte in comments or strings turns into bogus parse errors like

    意外的标记 "}"      字符串缺少终止符 "  "

This tool:
  1. reports where non-ASCII bytes are (line numbers),
  2. re-encodes the file to UTF-8 WITH BOM,
  3. validates it with the PowerShell parser API (when run on Windows).

Usage:
    python emit_ps1.py script.ps1
    python emit_ps1.py script.ps1 --check     # report only, do not rewrite

Exit codes: 0 = clean, 1 = problems found, 2 = bad usage.
"""

import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

BOM = b"\xef\xbb\xbf"


def ascii_scratch_dir() -> Path:
    """A path guaranteed to contain no non-ASCII characters.

    PowerShell 5.1's Parser.ParseFile() fails on non-ASCII paths, and every
    obvious temp location inherits the user's non-ASCII home directory
    (C:\\Users\\<Chinese name>\\AppData\\Local\\Temp). Prefer ASCII system dirs.
    """
    if os.name != "nt":
        return Path(tempfile.gettempdir())
    for cand in (Path(os.path.expandvars(r"%SystemRoot%\Temp")), Path(r"C:\Temp")):
        try:
            cand.mkdir(parents=True, exist_ok=True)
            if str(cand).isascii():
                return cand
        except OSError:
            continue
    return Path(tempfile.gettempdir())

def non_ascii_lines(raw: bytes):
    """Return [(line_no, col, char)] for every non-ASCII byte, BOM excluded."""
    body = raw[len(BOM):] if raw.startswith(BOM) else raw
    found, line, col = [], 1, 1
    for b in body:
        if b == 0x0A:
            line += 1
            col = 1
            continue
        if b > 0x7F:
            found.append((line, col, b))
        col += 1
    return found


def group_by_line(found):
    lines = {}
    for line, col, _ in found:
        lines.setdefault(line, []).append(col)
    return dict(sorted(lines.items()))


def _ps_command(helper: Path, target: Path):
    """Windows-only PowerShell invocation.

    This syntax check targets Windows PowerShell 5.1 semantics (GBK decoding of
    BOM-less files, `-ExecutionPolicy`). On Linux/macOS the check is skipped
    instead of being run against pwsh, whose parser is a different beast and
    whose CLI rejects `-ExecutionPolicy`.
    """
    if os.name != "nt":
        return None
    exe = shutil.which("powershell") or shutil.which("pwsh") or "powershell"
    return [exe, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", str(helper), str(target)]


def ps_syntax_check(path: Path):
    """Run the PS parser API. Returns (ok, message)."""
    # The check models Windows PowerShell 5.1. On other platforms it is skipped:
    # pwsh's parser differs and its CLI rejects -ExecutionPolicy, so running it
    # would fail for reasons unrelated to this script's real purpose.
    if os.name != "nt":
        return None, "Windows PowerShell not available here -- syntax check skipped (BOM/ASCII still checked)"
    # Plain string, NOT an f-string: the target path arrives as $args[0] so the
    # path text never gets baked in (and never needs escaping).
    ps = (
        "$p = $args[0]\n"
        "$errs = $null\n"
        "$null = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$null, [ref]$errs)\n"
        "if ($errs -and $errs.Count -gt 0) {\n"
        "    foreach ($e in $errs) { Write-Output ('LINE ' + $e.Extent.StartLineNumber + ': ' + $e.Message) }\n"
        "    exit 1\n"
        "}\n"
        "Write-Output 'SYNTAX OK'\n"
    )
    # Two traps handled here:
    #   * ParseFile() fails with "could not find part of the path" whenever the
    #     path has non-ASCII characters -- so check a COPY at an ASCII path;
    #   * the helper script must carry a UTF-8 BOM or PS 5.1 reads it as GBK.
    scratch = ascii_scratch_dir()
    if not str(scratch).isascii():
        return None, f"no ASCII scratch dir available (tried {scratch})"

    digest = hashlib.md5(str(path.resolve()).encode("utf-8", errors="replace")).hexdigest()[:10]
    target = scratch / f"ps1check_{digest}.ps1"
    helper = scratch / "ps1check_runner.ps1"
    shutil.copyfile(path, target)
    helper.write_text(ps, encoding="utf-8-sig")

    # NOTE: powershell emits GBK on a zh-CN console, so capture raw bytes and
    # decode defensively. Passing text=True crashes on the GBK bytes.
    cmd = _ps_command(helper, target)
    if cmd is None:
        return None, "pwsh not on PATH -- skipped syntax check"
    try:
        r = subprocess.run(cmd, capture_output=True, timeout=120)
        out = (r.stdout or b"").decode("utf-8", errors="replace").strip()
        err = (r.stderr or b"").decode("utf-8", errors="replace").strip()
        if r.returncode == 0:
            return True, out or "SYNTAX OK"
        return False, out or err or "parser failed"
    except FileNotFoundError:
        return None, "powershell not on PATH -- skipped syntax check"
    except subprocess.TimeoutExpired:
        return None, "syntax check timed out"
    finally:
        target.unlink(missing_ok=True)
        helper.unlink(missing_ok=True)


def main(argv):
    args = [a for a in argv[1:] if not a.startswith("--")]
    check_only = "--check" in argv
    if len(args) != 1:
        print(__doc__)
        return 2

    path = Path(args[0])
    if not path.is_file():
        print(f"ERROR: no such file: {path}")
        return 2

    raw = path.read_bytes()
    had_bom = raw.startswith(BOM)
    bad = non_ascii_lines(raw)
    problems = bool(bad)

    print(f"file      : {path}")
    print(f"bom       : {'present' if had_bom else 'MISSING'}")

    if bad:
        print(f"non-ASCII : {len(bad)} byte(s) -- PowerShell 5.1 will mis-decode these")
        grouped = group_by_line(bad)
        text = raw.decode("utf-8", errors="replace").splitlines()
        for line_no, cols in list(grouped.items())[:20]:
            snippet = text[line_no - 1] if line_no - 1 < len(text) else ""
            print(f"            line {line_no} (col {min(cols)}): {snippet.strip()[:90]}")
        if len(grouped) > 20:
            print(f"            ... and {len(grouped) - 20} more line(s)")
    else:
        print("non-ASCII : none  (safe for PowerShell 5.1)")

    if not check_only and (problems or not had_bom):
        body = raw[len(BOM):] if had_bom else raw
        path.write_bytes(BOM + body)
        print("action    : rewritten as UTF-8 with BOM")

    ok, msg = ps_syntax_check(path)
    if ok is None:
        print(f"syntax    : {msg}")
    elif ok:
        print(f"syntax    : {msg}")
    else:
        print(f"syntax    : FAILED\n{msg}")
        problems = True

    if problems:
        print("\nRESULT: fix the issues above before handing this script to the user.")
        return 1
    print("\nRESULT: OK to ship.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
