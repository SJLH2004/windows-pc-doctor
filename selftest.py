#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Self-test —— 交付前把「能不能安全地发给别人」这件事验一遍。

不需要 Windows 也能跑的部分：
  1. 每个 scripts/*.ps1 都是纯 ASCII + UTF-8 BOM（PowerShell 5.1 的硬要求）
  2. emit_ps1.py --check 对每个脚本都通过
  3. 文档里引用的 scripts/ 与 references/ 路径真实存在
  4. 所有 Python 脚本可编译

环境里有 pwsh 时追加：用 PowerShell AST 解析器校验每个 .ps1 的语法。

用法:
    python selftest.py
"""
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.join(ROOT, "scripts")
REFS = os.path.join(ROOT, "references")
BOM = b"\xef\xbb\xbf"

for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, ValueError):
        pass

failures = []


def check(name, fn):
    try:
        fn()
    except Exception as exc:  # noqa: BLE001
        failures.append(name)
        print("  FAIL  %s" % name)
        print("        %s" % exc)
    else:
        print("  PASS  %s" % name)


def require(cond, msg):
    if not cond:
        raise AssertionError(msg)


def ps1_files():
    if not os.path.isdir(SCRIPTS):
        return []
    return sorted(f for f in os.listdir(SCRIPTS) if f.lower().endswith(".ps1"))


def main():
    print("windows-pc-doctor self-test")
    print()
    if not ps1_files():
        print("  FAIL  找不到 scripts/*.ps1")
        return 1
    suite()
    print()
    if failures:
        print("FAILED %d check(s): %s" % (len(failures), ", ".join(failures)))
        return 1
    print("all checks passed")
    return 0


def suite():
    def t_encoding():
        for name in ps1_files():
            path = os.path.join(SCRIPTS, name)
            data = open(path, "rb").read()
            require(data.startswith(BOM), "%s 缺少 UTF-8 BOM" % name)
            body = data[len(BOM):]
            require(body, "%s 是空文件" % name)
            bad = [i for i, b in enumerate(body) if b > 127][:3]
            require(not bad, "%s 含非 ASCII 字节（首个偏移 %s）—— PowerShell 5.1 会乱码"
                              % (name, bad))
        print("        %d 个 .ps1 均为 ASCII + UTF-8 BOM" % len(ps1_files()))

    def t_emit_check():
        emit = os.path.join(SCRIPTS, "emit_ps1.py")
        require(os.path.isfile(emit), "缺 scripts/emit_ps1.py")
        for name in ps1_files():
            proc = subprocess.run(
                [sys.executable, emit, os.path.join(SCRIPTS, name), "--check"],
                capture_output=True, text=True)
            require(proc.returncode == 0,
                    "%s: emit_ps1 --check 退出码 %d\n%s"
                    % (name, proc.returncode, proc.stdout[-800:]))

    def t_doc_paths():
        pattern = re.compile(r"`((?:scripts|references)[\\/][\w.\-]+)`")
        checked = 0
        for doc in ("SKILL.md", "README.md"):
            path = os.path.join(ROOT, doc)
            if not os.path.isfile(path):
                continue
            text = open(path, encoding="utf-8").read()
            for rel in pattern.findall(text):
                local = os.path.join(ROOT, rel.replace("/", os.sep).replace("\\", os.sep))
                require(os.path.isfile(local),
                        "%s 引用了不存在的路径: %s" % (doc, rel))
                checked += 1
        require(checked > 0, "文档里没有可校验的路径引用")
        print("        %d 个文档路径引用全部存在" % checked)

    def t_py_compile():
        for name in sorted(os.listdir(SCRIPTS)):
            if not name.endswith(".py"):
                continue
            with open(os.path.join(SCRIPTS, name), encoding="utf-8") as fh:
                compile(fh.read(), name, "exec")
        print("        Python 脚本编译通过")

    def t_pwsh_ast():
        pwsh = shutil.which("pwsh")
        if not pwsh:
            print("  SKIP  PowerShell AST 校验（环境无 pwsh）")
            return
        for name in ps1_files():
            path = os.path.join(SCRIPTS, name).replace("'", "''")
            cmd = (
                "$e=$null; [void][System.Management.Automation.Language.Parser]"
                "::ParseFile('%s',[ref]$null,[ref]$e); "
                "if ($e -and $e.Count -gt 0) { $e | ForEach-Object { Write-Error $_.Message }; exit 1 } else { exit 0 }"
                % path
            )
            proc = subprocess.run([pwsh, "-NoProfile", "-NonInteractive", "-Command", cmd],
                                  capture_output=True, text=True)
            require(proc.returncode == 0,
                    "%s: PowerShell AST 解析失败\n%s" % (name, (proc.stderr or "")[-800:]))
        print("        %d 个 .ps1 通过 PowerShell AST 解析" % len(ps1_files()))

    check("PowerShell 编码（ASCII + BOM）", t_encoding)
    check("emit_ps1.py --check 全部通过", t_emit_check)
    check("文档引用的路径存在", t_doc_paths)
    check("Python 脚本可编译", t_py_compile)
    check("PowerShell 语法解析", t_pwsh_ast)


if __name__ == "__main__":
    sys.exit(main())
