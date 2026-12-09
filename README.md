# windows-pc-doctor

[![CI](https://github.com/SJLH2004/windows-pc-doctor/actions/workflows/ci.yml/badge.svg)](https://github.com/SJLH2004/windows-pc-doctor/actions/workflows/ci.yml)
![CI coverage](https://img.shields.io/badge/CI-Linux%20%2B%20Windows-informational)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)
![License](https://img.shields.io/badge/license-MIT-green)

**Evidence-first Windows triage and repair — diagnose before you touch anything.**

Windows 卡顿 / 崩溃排查、安全软件内核驱动残留清理、Windows Update 长期阻断、
Microsoft Store 与 UWP 安装失败修复。核心是**只读优先**的流程，以及一批
「不读完整事件消息就会误判」的踩坑结论。

---

## 为什么会有这个项目

大多数「电脑优化」教程的套路是：看到一个可疑进程 / 驱动，直接删。
结果是删错文件、断网、进不了系统。

这个仓库反过来：**先只跑只读体检，把证据摆出来，按概率排序，再决定动什么**。
里面的每条结论都来自真实排查，包括几条常见的误判陷阱：

- **Schannel 36871 通常是无害噪音**。它绝大多数情况是 UWP/AppContainer 沙盒
  拿不到 TLS 客户端凭据，不是网卡驱动或杀软的问题。决定性证据是完整消息里的
  `SSPI 客户端进程` 字段——如果写的是 `backgroundTaskHost` / `FileCoAuth` /
  `SearchHost` 等，立刻停止排查网络驱动。
- **`DISM /RestoreHealth` 不是万能药**。它走 WinHTTP 下载（忽略用户代理），
  卡在固定百分比就是 CDN 在停；`sfc /scannow` 完全本地，通常更快。
- **往 `hosts` 里加微软域名的硬编码 IP 会把 Store 搞坏**。IP 会过期。
- **单独 `sc config UsoSvc start= disabled` 扛不住重启**。累积更新安装后，
  servicing stack 会把它改回 `Start=2`。必须配一个开机 + 每 6 小时重新应用的计划任务。
- **PowerShell 5.1 会把无 BOM 的 UTF-8 当 GBK 读**，中文注释直接变成假的语法错误。

## 安全须知（先读）

这个工具集会碰服务、内核驱动和更新策略。它**只读优先**，但修复就是修复：

- **先跑 `scripts/triage.ps1`**，它只查询、不改任何东西。
- 每个改动步骤都是参数化 + 显式模式，**默认不执行破坏性动作**
  （`update-toggle.ps1` 默认 `-Mode Status`；`remove_driver_residue.ps1` 必须显式给 `-Name`）。
- 修复步骤需要**管理员权限**，并且先建**还原点 / 备份**。
  看清楚命令、明白影响面，再自己执行。
- 不提供任何担保。删错驱动可能导致断网或无法开机。拿不准就停下来继续取证。

## 快速开始

```powershell
# 1. 只读体检（不需要管理员，随便跑）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\triage.ps1

# 2. 看待修复项的状态（只读）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\update-toggle.ps1 -Mode Status

# 3. 需要时再动（管理员 PowerShell）
#    阻断更新（会注册开机 + 每 6 小时重新应用的计划任务）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\update-toggle.ps1 -Mode Block
#    恢复更新（装补丁前必须恢复）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\update-toggle.ps1 -Mode Restore
#    清理一个残留内核驱动（先确认型号，再给 -Name）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\remove_driver_residue.ps1 -Name TxArp
```

## 脚本

| 脚本 | 作用 | 会改动系统吗 |
|---|---|---|
| `scripts/triage.ps1` | 只读体检：OS/运行时长、CPU/内存/句柄 Top、内核驱动清单与风险标记、崩溃源（1000/1002、Kernel-Power 41、WER 1001、DCOM 10005/10010）、磁盘健康、非微软启动项与计划任务、更新服务状态、已注册杀软 | **不会** |
| `scripts/update-toggle.ps1` | 阻断 / 恢复 Windows Update。`-Mode Status` 只读；`Block` 会注册自愈计划任务，`Restore` 会移除它 | 仅 `Block` / `Restore` |
| `scripts/remove_driver_residue.ps1` | 删除残留内核驱动：WMI `Win32_Service.Delete()` + 注册表兜底 + `MoveFileEx` 延迟删除，带「锁定 vs 策略」判定 | 会（需管理员 + 显式 `-Name`） |
| `scripts/emit_ps1.py` | 交付前处理 `.ps1`：强制 UTF-8 BOM、扫描非 ASCII 字节、用 PowerShell 解析器校验语法 | 只处理指定文件 |

## 参考文档

| 文档 | 内容 |
|---|---|
| `references/driver-residue.md` | 驱动删不掉时的完整处理流程（服务删除、注册表、重启延迟删除、残留 `.sys`） |
| `references/update-blocking.md` | 阻断更新的层级与取舍（服务 / 计划任务 / 策略），以及为什么单点设置会失效 |
| `references/store-and-network.md` | Store 报错 `0x80072EE2` / `0x800703F0`、hosts 与 DNS 取证、Schannel 误判辨析 |
| `references/symptom-index.md` | 症状 → 可能原因速查 |

## 规范：给用户发 `.ps1` 之前

```powershell
python scripts/emit_ps1.py path\to\script.ps1 --check   # 只报告
python scripts/emit_ps1.py path\to\script.ps1           # 修正 BOM + 校验语法
```

要求：**纯 ASCII 内容 + UTF-8 BOM**。否则 PowerShell 5.1 会把中文注释当乱码，
报出「字符串缺少终止符」这类假语法错误。

## 自测

```bash
python selftest.py
```

不需要 Windows 也能跑编码检查：验证每个 `.ps1` 都是纯 ASCII + UTF-8 BOM、
`emit_ps1.py --check` 通过、文档里引用的脚本路径真实存在；如果环境里有
`pwsh`，再用 PowerShell AST 解析器验一遍语法。

## 已知边界

- 仅在 **Windows 10 / 11 + Windows PowerShell 5.1 / PowerShell 7** 实测；
  旧版 Windows 未验证。
- 驱动删除涉及具体厂商的卸载残留，**名字必须先在 `triage.ps1` 里确认**，
  不要照抄文档里的示例名。
- 阻断更新会影响安全补丁，属于权衡而非「优化」。装补丁前记得 `-Mode Restore`。

## 许可

MIT —— 见 [LICENSE](LICENSE)。使用即表示你理解：系统级修改的风险由操作者承担。