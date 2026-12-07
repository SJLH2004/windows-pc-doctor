# Changelog

## v1.0.2 — 2026-12-08

- `emit_ps1.py` 的语法校验现在**只在 Windows 上执行**。它要验的正是 Windows PowerShell 5.1
  对无 BOM UTF-8 的 GBK 误解码，而 pwsh 的解析器语义不同、CLI 也不接受 `-ExecutionPolicy`，
  在 Linux/macOS 上硬跑必然失败。非 Windows 平台明确跳过该步（BOM / ASCII 检查照常），
  语法覆盖交给 `selftest.py` 自己的 AST 检查。
- `ascii_scratch_dir()` 只在 Windows 上尝试 `%SystemRoot%\Temp`，避免在类 Unix 系统上
  创建出字面量目录。

## v1.0.1 — 2026-12-08

- CI：macOS 的 Python 3.9 在 `macos-latest` 上取不到（setup-python cache miss），
  最低版本改钉 `macos-13`；另加 `macos-latest` + Python 3.12，保留 arm64 覆盖。
  （v1.0.1 当时把语法校验改成「跨平台调用 pwsh」，方向错了，已在 v1.0.2 纠正。）

## v1.0.0 — 2026-12-01

首次公开。

- `scripts/triage.ps1` —— 只读体检：OS/运行时长、CPU/内存/句柄 Top、内核驱动清单
  与风险标记、崩溃源（1000/1002、Kernel-Power 41、WER 1001、DCOM 10005/10010）、
  磁盘与卷健康、非微软启动项与计划任务、更新服务状态、已注册杀软。
- `scripts/update-toggle.ps1` —— 阻断 / 恢复 Windows Update。默认 `-Mode Status`
  只读；`Block` 会注册开机 + 每 6 小时重新应用的计划任务（单次 `sc config` 扛不住
  重启，累积更新会把它改回来）；`Restore` 移除该任务。
- `scripts/remove_driver_residue.ps1` —— 残留内核驱动删除：WMI 删除 + 注册表兜底 +
  `MoveFileEx` 延迟删除，内置「文件被锁 vs 策略拦截」判定；需管理员与显式 `-Name`。
- `scripts/emit_ps1.py` —— 交付前处理：强制 UTF-8 BOM、扫描非 ASCII 字节、
  用 PowerShell 解析器校验语法（PowerShell 5.1 把无 BOM 的 UTF-8 当 GBK 读，
  中文注释会变成假语法错误）。
- `references/` —— 驱动残留、更新阻断、Store/网络取证、症状索引四篇。
- `selftest.py` —— 不需要 Windows 的编码与结构检查；有 `pwsh` 时追加 AST 语法校验。
