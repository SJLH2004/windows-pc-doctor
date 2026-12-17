---
name: windows-pc-doctor
description: Windows 体检与修复：只读健康检查、卡顿/崩溃诊断、安全软件内核驱动残留清理、Windows Update 长期阻断、Microsoft Store/UWP 安装失败修复（0x80072EE2 / 0x800703F0）。只读优先，改动前确认。
agent_created: true
---

# Windows PC Doctor

诊断和修复一台 Windows 机器，**不把它弄坏**。证据优先：枚举 → 测量 → 按概率排序（附数字）→ 才动手。

## 铁律

1. **只读优先**：第一次体检只跑查询，不动文件/注册表/服务/计划任务/启动项/环境变量。
2. **改动前确认**：打印确切命令、说明改动范围与影响面，等明确同意。
3. **不凭猜测归因**：读完整事件消息，不只看 Event ID（Schannel 36871 多为无害 UWP 沙盒噪音，不是驱动/杀软）。
4. **如实报告**：区分「已验证修复 / 预期修复 / 失败，需安全模式」。
5. **排序不要罗列**：按概率给出原因 + 支撑数据。
6. **先问用户要保留哪个软件**，再提出涉及它的操作。

## 受限环境（务必遵守）

| 受限 | 现象 | 绕法 |
|---|---|---|
| `sc.exe` | 某些安全策略下 `PROGRAM BLOCKED BY SECURITY POLICY` | `Invoke-CimMethod -MethodName Delete` 删 `Win32_Service`，或删 `HKLM\SYSTEM\CurrentControlSet\Services\<name>` |
| 非管理员 | `takeown` / `MoveFileEx` 拒绝访问 | 写脚本让用户用自己的管理员 PowerShell 跑 |
| `Win32_PnPSignedDriver` | 受限会话被拦 | 用 `Win32_SystemDriver` 枚举内核驱动 |

脚本必须**自检**：开头验证是否管理员，不是就退出并提示；优先 WMI 而不是 `sc.exe`。

## PowerShell 5.1 的 ASCII + BOM 铁律

PS 5.1 会把无 BOM 的 UTF-8 当 GBK 读 → 中文注释变假语法错误。
给用户的 `.ps1` 必须：**纯 ASCII 内容 + UTF-8 BOM**；匹配用 ASCII 子串（`Tencent` 而不是中文名）。
用 `python scripts/emit_ps1.py <file>` 一次完成（报告非 ASCII 行 → 重写 BOM → Windows 上校验语法）；`--check` 只报告。
`rmdir` 别名不接受 `/s /q`，用 `Remove-Item -LiteralPath <p> -Recurse -Force` 或 `cmd /c "rmdir /s /q <p>"`。

## 工作流

- **Phase 0**：确认目标范围与安全边界
- **Phase 1**：跑 `scripts/triage.ps1`（只读体检，不改任何东西）
- **Phase 2**：列出证据与排序，说明建议与影响面，**等授权**
- **Phase 3**：修复（`scripts/update-toggle.ps1` / `scripts/remove_driver_residue.ps1`，均需管理员且显式参数）

## 读什么（按需）

| 文件 | 什么时候读 |
|---|---|
| `references/driver-residue.md` | 驱动删不掉：服务删除 → 注册表 → MoveFileEx 延迟删除 → 残留 .sys |
| `references/update-blocking.md` | 阻断更新层级与取舍（为什么单次 `sc config` 扛不住重启） |
| `references/store-and-network.md` | Store 0x80072EE2 / 0x800703F0、hosts/DNS 取证、Schannel 误判辨析 |
| `references/symptom-index.md` | 症状 → 可能原因速查 |

## 交付格式

结束给紧凑的 before/after 表 + 未解决项与原因 + 可选后续（用户可拒绝）。无害残留就标无害，不要凑修复清单。
