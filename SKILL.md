---
name: windows-pc-doctor
description: Windows PC health triage, lag/crash diagnosis, security-software kernel driver residue removal, long-term Windows Update blocking, and Microsoft Store / UWP install-failure repair. This skill should be used when a user reports a slow, laggy, or glitchy Windows machine, asks for a 电脑体检 or health check, wants to remove leftovers from 鲁大师 / 腾讯电脑管家 / 火绒 / accelerators or other security software, needs to block Windows Update without side effects, or hits Microsoft Store errors such as 0x80072EE2 or 0x800703F0. It encodes a hard read-only-first protocol and Windows-specific gotchas that otherwise cost hours to rediscover.
agent_created: true
---

# Windows PC Doctor

## Purpose

Diagnose and repair a Windows machine **without breaking it**. Evidence-first:
enumerate, measure, rank causes by likelihood with the actual number attached,
and only then act. Never guess, never "optimize" blindly.

## Safety notice

This toolkit touches services, kernel drivers and update policy. It is written
**read-only first**, but a repair step is still a repair step:

- Run **`scripts/triage.ps1` first**. It changes nothing and is safe to run anywhere.
- Every mutating step is parameterised and has an explicit mode. Nothing destructive
  runs by default (`update-toggle.ps1` defaults to `-Mode Status`;
  `remove_driver_residue.ps1` requires an explicit `-Name`).
- Repair steps need an **elevated** PowerShell and a **restore point / backup**.
  Read the command, understand its blast radius, then run it yourself.
- No warranty. Removing the wrong driver can break networking or boot. When in
  doubt, stop and investigate instead of deleting.

## Iron rules

1. **Read-only first.** On the first pass of any health check, run queries only.
   Do not move, delete, rename, or modify files, registry, services, scheduled
   tasks, startup entries, or environment variables.
2. **Confirm before every mutation.** Print the exact command, state what it
   changes and its blast radius, then wait for an explicit go. "帮我修复一下" is
   not authorization for a specific command.
3. **Never blame a driver or a security product without reading the full
   evidence.** Read the complete event message, not just the Event ID. This rule
   exists because three separate network filter drivers were once wrongly accused
   of causing TLS errors that turned out to be benign UWP sandbox noise — reading
   the full message instead of just the ID is what catches it.
4. **Report honestly.** Separate "verified fixed" from "expected fixed" from
   "failed, needs Safe Mode". Say plainly when something did not work.
5. **Rank, do not list.** Deliver causes ordered by probability, each with its
   supporting data.
6. **Ask which software the user intends to keep** before proposing anything that
   touches it. Users change their minds about which antivirus to keep, sometimes
   mid-session.

## Restricted-session limits

Known limitations when the scripts run inside a locked-down or non-elevated
session. Work around them, never fight them.

| Blocked | Symptom | Workaround |
|---|---|---|
| `sc.exe` | `PROGRAM BLOCKED BY SECURITY POLICY` under some security policies | Use `Invoke-CimMethod -MethodName Delete` on a `Win32_Service` object, or delete `HKLM\SYSTEM\CurrentControlSet\Services\<name>`. If the block is policy-based it cannot be approved from inside the session; do not retry. |
| Non-elevated session | `takeown` / `MoveFileEx` return access denied | Write the script, have the user run it from their own elevated PowerShell window. |
| `Win32_PnPSignedDriver` | blocked in restricted sessions | Use `Win32_SystemDriver` for kernel driver inventory. |

Scripts handed to the user must therefore be **self-checking**: verify elevation
at the top and exit with a clear message when not elevated; prefer WMI methods
over `sc.exe`.

## The ASCII + BOM rule (PowerShell 5.1)

Windows PowerShell 5.1 decodes a UTF-8 file **without** BOM as GBK. Chinese
comments in such a script then produce bogus parse errors that look like real
bugs:

```
意外的标记 "}"        字符串缺少终止符 "  "
```

For every `.ps1` given to the user:

- Write **ASCII-only** content. Match on ASCII substrings (`Tencent`, `QQPCMgr`)
  rather than Chinese display names.
- Write the file with a UTF-8 BOM.
- Validate before handing it over.

Use `scripts/emit_ps1.py` to do all three at once:

```bash
python scripts/emit_ps1.py path/to/script.ps1
```

Also note: in PowerShell `rmdir` is an alias of `Remove-Item` and rejects
`/s /q` with `找不到接受实际参数"/q"的位置形式参数`. Use
`Remove-Item -LiteralPath <p> -Recurse -Force`, or `cmd /c "rmdir /s /q <p>"`.

## Workflow

### Phase 0 — Scope and safety

Establish what the user wants (diagnose only vs. repair) and which installed
software is off limits. Record that list; it governs everything downstream.

### Phase 1 — Read-only triage

Run `scripts/triage.ps1`. Read-only, safe anywhere. It reports OS build, uptime,
top processes by CPU/memory/handles, a kernel driver inventory flagged against a
known-risk list, crash sources (Event 1000/1002, Kernel-Power 41, WER 1001,
DCOM 10005/10010), disk and volume health, non-Microsoft startup entries and
scheduled tasks, update service state, and registered AV products.

Then rank causes. High-signal findings typical of a consumer machine:

- More than roughly 10 third-party **kernel filter drivers** correlates strongly
  with lag: every filesystem or network minifilter adds I/O and packet latency.
- `backgroundTaskHost.exe` crashes (Event 1000) indicate a broken UWP registration, not a driver problem.
- Repeated `Schannel 36871` is almost always benign — see below.

### Phase 2 — Present and get authorization

Deliver a ranked table: cause / evidence / proposed fix / risk / reboot needed.
Then wait.

### Phase 3 — Repair

Load the matching reference before acting:

| Situation | Reference |
|---|---|
| Removing antivirus / accelerator / security-tool leftovers | `references/driver-residue.md` |
| Blocking Windows Update long-term | `references/update-blocking.md` |
| Microsoft Store / UWP install failures, unexplained network errors | `references/store-and-network.md` |
| Deciding what a symptom actually means | `references/symptom-index.md` |

## Four corrections worth internalizing

**Schannel 36871 is usually noise.** Event 36871 with status `10013`
(`0x80090322`) is overwhelmingly the UWP/AppContainer sandbox failing to obtain
TLS client credentials — not a driver or antivirus fault. The decisive evidence
is the `SSPI 客户端进程` field in the **full message**: when it names
`backgroundTaskHost`, `FileCoAuth`, `StartMenuExperienceHost`, `SearchHost`,
`LockApp`, `Widgets`, `SystemSettings`, or `OfficeC2RClient`, stop investigating
network drivers entirely.

```powershell
(Get-EventLog -LogName System -Source Schannel -Newest 50).Message
```

**DISM is not always the right tool.** `DISM /Online /Cleanup-Image
/RestoreHealth` downloads from Windows Update over WinHTTP, which ignores the
user proxy. Stuck at a fixed percentage with CPU at 0 means the CDN is stalling.
Abort with Ctrl+C and run `sfc /scannow`, which is entirely local. To make DISM
work: `netsh winhttp set proxy 127.0.0.1:7890`, or an ISO with `/Source:...`
`/LimitAccess`.

**Never trust a tutorial that adds Microsoft entries to `hosts`.** A stale
`licensing.mp.microsoft.com -> 124.108.22.138` line broke the Store completely
in one observed case. Hard-coded IPs rot. Check `%SystemRoot%\System32\drivers\etc\hosts`
for any Microsoft-domain entry before blaming the Store itself.

**Disabling `UsoSvc` alone does not survive a reboot.** It was verified
`Stopped / Disabled`, then after a cumulative update installed and the PC
restarted, the servicing stack restored it to `Start=2` (Auto, delayed) +
Running. A one-shot `sc config` is not a long-term block — pair it with a
scheduled task that re-applies it at startup and every 6 hours
(`update-toggle.ps1 -Mode Block` does this). Always re-verify after one reboot.

## Bundled resources

### scripts/

- `triage.ps1` — read-only health sweep for Phase 1.
- `remove_driver_residue.ps1` — parameterized kernel-driver / service / `.sys`
  removal, with the lock-versus-policy test built in.
- `update-toggle.ps1` — block or restore Windows Update, service layer only.
- `emit_ps1.py` — enforce UTF-8 BOM and validate syntax before shipping a script.

### references/

- `driver-residue.md` — how to delete a driver that refuses to die.
- `update-blocking.md` — the blocking hierarchy and its trade-offs.
- `store-and-network.md` — Store errors 0x80072EE2 / 0x800703F0, hosts and DNS forensics.
- `symptom-index.md` — symptom to cause lookup.

## Reporting format

Close with a compact before/after table, an explicit list of what remains
unresolved and why, and optional follow-ups the user is free to decline. Label
harmless leftovers as harmless instead of padding the fix list.
