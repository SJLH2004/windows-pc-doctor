# Blocking Windows Update long-term

## The three services

| Service | Role | Safe to disable? |
|---|---|---|
| `UsoSvc` | Update Orchestrator — schedules the scan, drives download/install, raises the reboot nag | **Yes. This is the correct off switch.** |
| `wuauserv` | Windows Update engine | **No.** Must stay Manual or Auto. Disabled = Microsoft Store breaks. |
| `WaaSMedicSvc` | "Update medic" — a protected service that repairs update components and can re-enable `UsoSvc` | Config is immutable; stop it instead |

## Blocking hierarchy (least to most collateral damage)

1. **`UsoSvc` → Disabled.** Kills orchestration. No scan, no download, no
   install, no reboot prompt. Zero effect on anything else. **Recommended.**
2. **Scheduled tasks.** `\Microsoft\Windows\UpdateOrchestrator\*` and
   `\Microsoft\Windows\WaaSMedic\PerformRemediation`. Worth checking that
   `PerformRemediation` does not exist — it is the medic's re-enable channel.
3. **Group policy / registry.** `AUOptions=2` (notify only),
   `DeferQualityUpdatesPeriodInDays`. Clean and reversible.
4. **`gpedit` → 配置自动更新 → 已禁用.** Clean on Pro/Enterprise.
5. **Network layer — metered connection, hosts entries, DNS blocking.** Avoid.
   A metered connection also throttles OneDrive sync, Store auto-update and
   background sync. Users notice immediately and reject it. Hosts entries break
   Store licensing outright.

Do not use "暂停更新 5 周" as a long-term answer — it expires and users ask for
something durable.

## ⚠ Disabling `UsoSvc` alone does NOT survive a reboot

Verified sequence, observed on a real cumulative update:

1. `sc.exe config UsoSvc start= disabled` → confirmed `Stopped / Disabled`.
2. That night, `KB5068865` was installed.
3. Next morning after boot: `UsoSvc` was back to **`Start=2` (Auto) + `DelayedAutoStart=1` + Running**.

The Windows servicing stack restores update components to defaults when it
finalizes a cumulative update across a shutdown/boot. A one-shot registry edit
is therefore not a long-term block.

**Fix: make the block self-healing.** Disable `UsoSvc` *and* register a task
that re-applies it — at startup, plus a periodic repeat in case servicing
restores it later in the session:

```powershell
$dir = 'C:\ProgramData\PCDoctor'
$payload = Join-Path $dir 'block_update.ps1'
# payload: ChangeStartMode UsoSvc -> Disabled (WMI), then Stop-Service -Force
$act  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$payload`""
$trg  = @(
    (New-ScheduledTaskTrigger -AtStartup),
    (New-ScheduledTaskTrigger -Once -At ([DateTime]::Today) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration (New-TimeSpan -Days 3650))
)
$prin = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName 'PCDoctor Block Windows Update' -TaskPath '\PCDoctor\' -Action $act -Trigger $trg -Principal $prin -Force
```

Notes:

- Do **not** use `-AtLogOn` together with a `SYSTEM` principal — registration is
  unreliable.
- `update-toggle.ps1 -Mode Block` does this automatically; `-Mode Restore`
  removes the task so it does not fight the restore.
- **Always re-verify after one reboot.** That is the only proof the block is durable.

## The command set

```powershell
sc.exe config UsoSvc start= disabled
Stop-Service UsoSvc -Force
Stop-Service WaaSMedicSvc -Force
sc.exe config wuauserv start= demand      # demand == Manual

# optional, notify-only so a manual "Check for updates" still lists patches
Set-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Name AUOptions -Value 2 -Type DWord
```

`sc.exe config WaaSMedicSvc start= disabled` returns **`[SC] ChangeServiceConfig
失败 5: 拒绝访问`**. This is expected: the service is PPL-protected and Windows
denies configuration changes even to Administrators. Do not retry, do not treat
it as a failure. Stopping it plus the absence of its remediation scheduled task
is sufficient.

Automated and reversible: `scripts/update-toggle.ps1 -Mode Block | Restore | Status`.

## Two Store killers to never touch

- `NoAutoUpdate = 1` under
  `HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU` — breaks Store
  licensing.
- `wuauserv` set to `Disabled` — Store cannot install.

If a Store break appears after any update-blocking work, check these two first.

## Restoring to install patches

```powershell
sc.exe config UsoSvc start= auto
Start-Service UsoSvc
# Settings -> Windows Update -> Check for updates
```

Offer to install the block/restore pair as two scripts so patching stays a
one-click operation rather than a reason to leave updates permanently on.
