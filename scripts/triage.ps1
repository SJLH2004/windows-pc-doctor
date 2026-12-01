# =====================================================================
# triage.ps1 -- READ-ONLY Windows health sweep. Changes nothing.
# ASCII only (PowerShell 5.1 mis-decodes UTF-8 without BOM).
# Usage:  powershell -NoProfile -ExecutionPolicy Bypass -File triage.ps1
# =====================================================================

$ErrorActionPreference = 'Continue'
$since = (Get-Date).AddDays(-7)

function Head($s) { Write-Host "" ; Write-Host ("========== " + $s + " ==========") }

# ---------------------------------------------------------------- 0
Head "0  ADMIN STATUS"
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
Write-Host ("elevated : " + $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
Write-Host ("user     : " + $env:USERNAME)

# ---------------------------------------------------------------- 1
Head "1  OS / UPTIME"
$os = Get-CimInstance Win32_OperatingSystem
Write-Host ("caption      : " + $os.Caption)
Write-Host ("build        : " + $os.BuildNumber + "." + $os.Version)
Write-Host ("installed    : " + $os.InstallDate)
Write-Host ("last boot    : " + $os.LastBootUpTime)
$up = (Get-Date) - $os.LastBootUpTime
Write-Host ("uptime       : " + [math]::Round($up.TotalHours, 1) + " h")
Write-Host ("free RAM     : " + [math]::Round($os.FreePhysicalMemory / 1MB, 2) + " GB of " + [math]::Round($os.TotalVisibleMemorySize / 1MB, 2) + " GB")
Write-Host ("processes    : " + (Get-Process).Count)

# ---------------------------------------------------------------- 2
Head "2  TOP CPU PROCESSES"
Get-Process | Sort-Object CPU -Descending | Select-Object -First 10 |
    Select-Object @{n='Proc';e={$_.ProcessName}}, @{n='CPU_s';e={[math]::Round($_.CPU,1)}}, @{n='WS_MB';e={[math]::Round($_.WorkingSet64/1MB,0)}}, Id |
    Format-Table -AutoSize | Out-String | Write-Host

Head "2b TOP MEMORY PROCESSES"
Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 |
    Select-Object @{n='Proc';e={$_.ProcessName}}, @{n='WS_MB';e={[math]::Round($_.WorkingSet64/1MB,0)}}, Id |
    Format-Table -AutoSize | Out-String | Write-Host

# ---------------------------------------------------------------- 3
Head "3  KERNEL DRIVER INVENTORY"
$all = Get-CimInstance Win32_SystemDriver
Write-Host ("total drivers      : " + $all.Count)
$risky = 'TFsFlt|qmbsec|TxArp|QQSysMon|TSSysKit|QMSmb|QMUdisk|TcHardWare|TsNetHlp|TAOKernel|TAOAccel|Ludashi|Ld9Box|netfilter2|heyboxfilter|hrndis6|IDMWFP|xlwfp|OrayVGC|kprocesshacker|SysPlant|EagleXNt|asw|avkmgr|kl'
$hit = $all | Where-Object { $_.Name -match $risky }
if ($hit) {
    Write-Host "-- third-party / known-risk drivers --"
    $hit | Select-Object Name, State, StartMode | Sort-Object StartMode, Name | Format-Table -AutoSize | Out-String | Write-Host
    Write-Host ("running count : " + ($hit | Where-Object { $_.State -eq 'Running' }).Count)
} else { Write-Host "no known-risk drivers found" }

Write-Host "-- non-Microsoft drivers with a State of Running --"
$nonms = $all | Where-Object {
    $_.State -eq 'Running' -and
    $_.PathName -and
    -not ($_.PathName -match '^\s*\\?\\?\\?SystemRoot\\system32|^\\SystemRoot\\system32|C:\\Windows\\system32|C:\\Windows\\System32')
}
$nonms | Select-Object Name, StartMode, PathName | Sort-Object Name | Format-Table -AutoSize -Wrap | Out-String | Write-Host

# ---------------------------------------------------------------- 4
Head "4  CRASH / HANG EVIDENCE (last 7 days)"
function Ev($log, $ids, $label) {
    Write-Host ("-- " + $label + " --")
    try {
        $e = Get-WinEvent -FilterHashtable @{LogName=$log; Id=$ids; StartTime=$since} -ErrorAction Stop
        $e | Group-Object Id, ProviderName | ForEach-Object {
            Write-Host ("   " + $_.Name + "   x" + $_.Count)
        }
        $e | Group-Object -Property { $_.Properties[0].Value } -ErrorAction SilentlyContinue |
            Sort-Object Count -Descending | Select-Object -First 6 |
            ForEach-Object { Write-Host ("      top: " + $_.Name + "  x" + $_.Count) }
    } catch { Write-Host ("   (none or unreadable: " + $log + ")") }
}
Ev 'Application' @(1000,1002) 'App crash / hang (1000,1002)'
Ev 'System'      @(41)        'Kernel-Power 41 (unclean shutdown)'
Ev 'Application' @(1001)      'WER 1001'
Ev 'System'      @(10005,10010) 'DCOM 10005 / 10010'

# ---------------------------------------------------------------- 5
Head "5  SCHANNEL TLS ERRORS (last 24 h)"
try {
    $sch = Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='Schannel'; StartTime=(Get-Date).AddHours(-24)} -ErrorAction Stop
    Write-Host ("count : " + $sch.Count)
    # ASCII-only extraction: the offending process appears in the message as
    # something.exe. Do NOT try to regex the localized field label.
    $sch | ForEach-Object { $_.Message } | Select-String -Pattern '\w+\.exe' -AllMatches |
        ForEach-Object { $_.Matches } | ForEach-Object { $_.Value.ToLower() } |
        Group-Object | Sort-Object Count -Descending | Select-Object -First 12 |
        ForEach-Object { Write-Host ("   x" + $_.Count + "  " + $_.Name) }
    Write-Host "(backgroundTaskHost / StartMenuExperienceHost / SearchHost / Widgets / ShellExperience / SystemSettings / OfficeC2RClient"
    Write-Host " => benign UWP AppContainer TLS noise, NOT a driver or antivirus fault)"
} catch { Write-Host "no Schannel events in the last 24 h" }

# ---------------------------------------------------------------- 6
Head "6  DISK / VOLUME"
try { Get-PhysicalDisk -ErrorAction Stop | Select-Object FriendlyName, MediaType, HealthStatus, OperationalStatus, @{n='Size_GB';e={[math]::Round($_.Size/1GB,0)}} | Format-Table -AutoSize | Out-String | Write-Host }
catch { Write-Host "(Get-PhysicalDisk unavailable)" }
Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' |
    Select-Object DeviceID, @{n='Free_GB';e={[math]::Round($_.FreeSpace/1GB,1)}}, @{n='Total_GB';e={[math]::Round($_.Size/1GB,1)}},
                  @{n='PctFree';e={if($_.Size){[math]::Round($_.FreeSpace/$_.Size*100,1)}}} |
    Format-Table -AutoSize | Out-String | Write-Host

# ---------------------------------------------------------------- 7
Head "7  STARTUP (non-Microsoft)"
Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue |
    Where-Object { $_.Location -notmatch 'Windows Defender|Microsoft' } |
    Select-Object Name, Location, Command | Sort-Object Location | Format-Table -AutoSize -Wrap | Out-String | Write-Host

Head "7b SCHEDULED TASKS (non-Microsoft, enabled)"
Get-ScheduledTask -ErrorAction SilentlyContinue |
    Where-Object { $_.State -ne 'Disabled' -and $_.TaskPath -notmatch '^\\Microsoft' } |
    Select-Object TaskName, TaskPath, State | Sort-Object TaskPath | Format-Table -AutoSize -Wrap | Out-String | Write-Host

# ---------------------------------------------------------------- 8
Head "8  WINDOWS UPDATE SERVICES (must NOT all be disabled)"
Get-CimInstance Win32_Service -Filter "Name='UsoSvc' or Name='wuauserv' or Name='WaaSMedicSvc' or Name='BITS' or Name='DoSvc'" |
    Select-Object Name, State, StartMode | Format-Table -AutoSize | Out-String | Write-Host
Write-Host "wuauserv must stay Manual or Auto -- Disabled breaks Microsoft Store."
try {
    $au = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction Stop
    Write-Host ("NoAutoUpdate : " + $au.NoAutoUpdate + "   (1 = Store killer)")
    Write-Host ("AUOptions    : " + $au.AUOptions)
} catch { Write-Host "no WindowsUpdate policy keys set" }

Head "8b UPDATE SELF-HEALING TASKS"
foreach ($t in @('\Microsoft\Windows\WaaSMedic\PerformRemediation','\Microsoft\Windows\UpdateOrchestrator\Schedule Scan','\Microsoft\Windows\UpdateOrchestrator\USO_UxBroker','\Microsoft\Windows\WindowsUpdate\Scheduled Start')) {
    $x = Get-ScheduledTask -TaskName ($t -split '\\')[-1] -TaskPath ($t.Substring(0, $t.LastIndexOf('\'))) -ErrorAction SilentlyContinue
    if ($x) { Write-Host ("   PRESENT : " + $t + "  [" + $x.State + "]") } else { Write-Host ("   absent  : " + $t) }
}

# ---------------------------------------------------------------- 9
Head "9  STORE CHAIN"
Get-Service AppXSvc, ClipSVC, InstallService, TokenBroker, wuauserv -ErrorAction SilentlyContinue |
    Select-Object Name, Status, StartType | Format-Table -AutoSize | Out-String | Write-Host

# ---------------------------------------------------------------- 10
Head "10 SECURITY CENTER REGISTRATIONS"
Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction SilentlyContinue |
    Select-Object displayName, productState, pathToSignedProductExe | Format-List | Out-String | Write-Host
Write-Host "productState decoding: second byte 0x01 = OFF, 0x10/0x11 = ON  (Defender OFF = 393472, ON = 397312)"
Write-Host "A zombie entry pointing at a deleted exe keeps Defender suppressed."
try {
    Get-MpComputerStatus -ErrorAction Stop | Select-Object AntivirusEnabled, RealTimeProtectionEnabled, AMServiceEnabled, AntivirusSignatureLastUpdated | Format-List | Out-String | Write-Host
} catch { Write-Host "(Defender status unavailable)" }

# ---------------------------------------------------------------- 11
Head "11 HOSTS FILE (a common self-inflicted breakage)"
$h = Join-Path $env:windir 'System32\drivers\etc\hosts'
$lines = Get-Content -LiteralPath $h -ErrorAction SilentlyContinue | Where-Object { $_.Trim() -and $_ -notmatch '^\s*#' }
if ($lines) { $lines | ForEach-Object { Write-Host ("   " + $_) } } else { Write-Host "   (clean)" }
Write-Host "Any line pointing a microsoft.com host at a hardcoded IP is a red flag."

Write-Host ""
Write-Host "=== triage complete (read-only, nothing was changed) ==="
