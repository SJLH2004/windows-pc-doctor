# =====================================================================
# update-toggle.ps1 -- block or restore Windows Update, service layer only.
#
#   .\update-toggle.ps1 -Mode Status    # read-only report
#   .\update-toggle.ps1 -Mode Block
#   .\update-toggle.ps1 -Mode Restore   # run this before installing patches
#
# WHY THE SERVICE LAYER:
#   Network-layer tricks (metered connection, hosts entries, DNS blocking)
#   also throttle OneDrive, Store auto-update and background sync. Users
#   notice and reject that. UsoSvc is the orchestration service: kill it and
#   there is no scan, no download, no install, no reboot nagging -- while
#   every other app keeps full network access.
#
# DURABILITY WARNING (learned the hard way):
#   "sc config UsoSvc start= disabled" alone does NOT survive a reboot. After
#   a cumulative update (e.g. KB5068865) is installed and the PC restarts, the
#   servicing stack restores UsoSvc to Start=2 (Auto, delayed) + Running.
#   -Mode Block therefore ALSO registers a scheduled task that re-applies the
#   block at startup and every 6 hours. -Mode Restore removes it.
#   Verify after the next reboot that UsoSvc is still Disabled.
#
# HARD CONSTRAINT: wuauserv must stay Manual (or Auto). Disabling it breaks
# Microsoft Store. Setting NoAutoUpdate=1 also breaks Store. Never do either.
#
# ASCII only (PowerShell 5.1 mis-decodes UTF-8 without BOM).
# =====================================================================
param(
    [ValidateSet('Status','Block','Restore')] [string] $Mode = 'Status'
)

$ErrorActionPreference = 'Continue'
function Ok($s)   { Write-Host ("  [OK]   " + $s) }
function Bad($s)  { Write-Host ("  [FAIL] " + $s) }
function Note($s) { Write-Host ("  [note] " + $s) }

$svcs = @('UsoSvc','wuauserv','WaaSMedicSvc','BITS','DoSvc')
$taskName = 'PCDoctor Block Windows Update'

function Show-State {
    Write-Host "=== update-related services ==="
    Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
        Where-Object { $svcs -contains $_.Name } |
        Select-Object Name, State, StartMode |
        Sort-Object Name | Format-Table -AutoSize | Out-String | Write-Host

    Write-Host "=== self-healing / orchestration tasks ==="
    $tasks = @(
        '\Microsoft\Windows\WaaSMedic\PerformRemediation',
        '\Microsoft\Windows\UpdateOrchestrator\Schedule Scan',
        '\Microsoft\Windows\UpdateOrchestrator\USO_UxBroker',
        '\Microsoft\Windows\UpdateOrchestrator\Reboot',
        '\Microsoft\Windows\WindowsUpdate\Scheduled Start'
    )
    foreach ($t in $tasks) {
        $n = ($t -split '\\')[-1]
        $p = $t.Substring(0, $t.LastIndexOf('\'))
        $x = Get-ScheduledTask -TaskName $n -TaskPath $p -ErrorAction SilentlyContinue
        if ($x) { Write-Host ("   PRESENT [" + $x.State + "] : " + $t) } else { Write-Host ("   absent           : " + $t) }
    }

    Write-Host "=== policy / network side effects ==="
    $auPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    if (Test-Path -LiteralPath $auPath) {
        $au = Get-ItemProperty -LiteralPath $auPath
        Write-Host ("   NoAutoUpdate : " + $au.NoAutoUpdate + "   (must not be 1)")
        Write-Host ("   AUOptions    : " + $au.AUOptions + "   (2 = notify only)")
    } else { Write-Host "   no WindowsUpdate policy keys" }
    $wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    if (Test-Path -LiteralPath $wu) {
        $d = Get-ItemProperty -LiteralPath $wu -ErrorAction SilentlyContinue
        Write-Host ("   DeferFeatureUpdatesPeriodInDays : " + $d.DeferFeatureUpdatesPeriodInDays)
        Write-Host ("   DeferQualityUpdatesPeriodInDays : " + $d.DeferQualityUpdatesPeriodInDays)
    }

    Write-Host "=== Store chain (all must be Running) ==="
    Get-Service AppXSvc, ClipSVC, InstallService, TokenBroker -ErrorAction SilentlyContinue |
        Select-Object Name, Status | Format-Table -AutoSize | Out-String | Write-Host

    Write-Host "=== self-healing task (needed for the block to survive a reboot) ==="
    $t = Get-ScheduledTask -TaskName $taskName -TaskPath '\PCDoctor\' -ErrorAction SilentlyContinue
    if ($t) { Write-Host ("   PRESENT [" + $t.State + "] : \PCDoctor\" + $t.TaskName) }
    else    { Write-Host "   absent -- the block will NOT survive the next reboot" }

    Write-Host "=== verdict ==="
    $u = Get-CimInstance Win32_Service -Filter "Name='UsoSvc'" -ErrorAction SilentlyContinue
    if (-not $u)                     { Write-Host "   UsoSvc missing -- unusual, verify manually" }
    elseif ($u.StartMode -eq 'Disabled') { Write-Host "   UPDATES BLOCKED  (UsoSvc disabled)" }
    else                             { Write-Host "   UPDATES ACTIVE   (UsoSvc StartMode = " + $u.StartMode + ")" }
}

function Set-StartMode($name, $mode) {
    # WMI ChangeStartMode avoids sc.exe, which is frequently unavailable.
    $s = Get-CimInstance Win32_Service -Filter ("Name='" + $name + "'") -ErrorAction SilentlyContinue
    if (-not $s) { Note "$name not found"; return }
    $r = Invoke-CimMethod -InputObject $s -MethodName ChangeStartMode -Arguments @{StartMode=$mode} -ErrorAction SilentlyContinue
    if ($r -and $r.ReturnValue -eq 0) { Ok "$name -> $mode" }
    else {
        Bad ("$name ChangeStartMode rv=" + $r.ReturnValue)
        Note ("manual:  sc.exe config $name start= " + $mode.ToLower())
    }
}

if ($Mode -eq 'Status') { Show-State; exit 0 }

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "ERROR: -Mode $Mode needs elevation. Right-click PowerShell -> Run as administrator."
    exit 1
}

if ($Mode -eq 'Block') {
    Write-Host "=== BLOCKING WINDOWS UPDATE (service layer) ==="
    Set-StartMode 'UsoSvc' 'Disabled'
    Stop-Service -Name UsoSvc -Force -ErrorAction SilentlyContinue

    # WaaSMedicSvc is PPL-protected. sc.exe config on it always returns
    # "[SC] ChangeServiceConfig FAILED 5: Access is denied" -- even as
    # Administrator. That is EXPECTED, not a failure. Stopping the service
    # plus the absence of its remediation task is enough.
    Note "WaaSMedicSvc is PPL-protected -- 'Access is denied' on config change is normal."
    Stop-Service -Name WaaSMedicSvc -Force -ErrorAction SilentlyContinue
    $w = Get-Service -Name WaaSMedicSvc -ErrorAction SilentlyContinue
    if ($w) { Write-Host ("   WaaSMedicSvc : " + $w.Status + " / " + $w.StartType) }

    # Keep wuauserv demand-start: Store needs it on demand, but nothing
    # will start it automatically once UsoSvc is gone.
    Set-StartMode 'wuauserv' 'Manual'
    Note "wuauserv deliberately left Manual -- disabling it breaks Microsoft Store."

    # Optional: notify-only, so a manual 'Check for updates' still lists.
    $auPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    if (-not (Test-Path -LiteralPath $auPath)) { New-Item -Path $auPath -Force | Out-Null }
    Set-ItemProperty -LiteralPath $auPath -Name 'AUOptions' -Value 2 -Type DWord -ErrorAction SilentlyContinue
    if ((Get-ItemProperty -LiteralPath $auPath -ErrorAction SilentlyContinue).NoAutoUpdate -eq 1) {
        Remove-ItemProperty -LiteralPath $auPath -Name 'NoAutoUpdate' -ErrorAction SilentlyContinue
        Note "removed NoAutoUpdate=1 (it breaks the Store)"
    }
    # ------------------------------------------------------------------
    # CRITICAL: a one-shot "sc config UsoSvc start= disabled" does NOT
    # survive a reboot. Observed: after KB5068865 was
    # installed and the PC rebooted, the servicing stack restored UsoSvc to
    # Start=2 (Auto, delayed) + Running. So the block must be re-applied
    # on every boot, and periodically in case servicing restores it later
    # in the session.
    # ------------------------------------------------------------------
    Write-Host ""
    Write-Host "--- installing the self-healing task (without it the block does not survive a reboot) ---"
    $dir = 'C:\ProgramData\PCDoctor'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
    $taskScript = Join-Path $dir 'block_update.ps1'

    $payload = @'
# PCDoctor -- re-apply the Windows Update block. Idempotent. ASCII only.
# UsoSvc = Update Orchestrator: disabled = no scan / download / install / nag.
# wuauserv stays Manual on purpose: disabling it breaks Microsoft Store.
$s = Get-CimInstance Win32_Service -Filter "Name='UsoSvc'" -ErrorAction SilentlyContinue
if ($s) {
    $r = Invoke-CimMethod -InputObject $s -MethodName ChangeStartMode -Arguments @{StartMode='Disabled'} -ErrorAction SilentlyContinue
    if (-not $r -or $r.ReturnValue -ne 0) { & sc.exe config UsoSvc start= disabled }
}
Stop-Service UsoSvc -Force -ErrorAction SilentlyContinue
'@
    [System.IO.File]::WriteAllText($taskScript, $payload, (New-Object System.Text.UTF8Encoding($true)))
    Ok "payload written: $taskScript"

    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$taskScript`""
    # AtStartup covers a normal boot; the 6h repeat covers servicing restoring
    # UsoSvc AFTER the startup task ran. -AtLogOn is avoided: it does not pair
    # reliably with a SYSTEM principal and can fail registration.
    $trg = @(
        (New-ScheduledTaskTrigger -AtStartup),
        (New-ScheduledTaskTrigger -Once -At ([DateTime]::Today) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration (New-TimeSpan -Days 3650))
    )
    $prin = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $set  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -Hidden
    Unregister-ScheduledTask -TaskName $taskName -TaskPath '\PCDoctor\' -Confirm:$false -ErrorAction SilentlyContinue
    try {
        Register-ScheduledTask -TaskName $taskName -TaskPath '\PCDoctor\' -Action $act -Trigger $trg -Principal $prin -Settings $set -Force -ErrorAction Stop | Out-Null
        Ok "scheduled task registered: \PCDoctor\$taskName"
    } catch { Bad ("Register-ScheduledTask failed: " + $_.Exception.Message) }

    Write-Host ""
    Show-State
    exit 0
}

if ($Mode -eq 'Restore') {
    Write-Host "=== RESTORING WINDOWS UPDATE ==="
    Unregister-ScheduledTask -TaskName $taskName -TaskPath '\PCDoctor\' -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "  (removed the self-healing task so it does not fight the restore)"
    Set-StartMode 'UsoSvc' 'Auto'
    Start-Service -Name UsoSvc -ErrorAction SilentlyContinue
    Set-StartMode 'wuauserv' 'Manual'
    Write-Host ""
    Write-Host "Now open  Settings -> Windows Update -> Check for updates."
    Write-Host "When finished, re-block with:  .\update-toggle.ps1 -Mode Block"
    Write-Host ""
    Show-State
    exit 0
}
