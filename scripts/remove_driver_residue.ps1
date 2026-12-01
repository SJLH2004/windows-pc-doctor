# =====================================================================
# remove_driver_residue.ps1 -- remove a leftover kernel driver safely.
#
#   .\remove_driver_residue.ps1 -Name TxArp
#   .\remove_driver_residue.ps1 -Name LudashiProtect -SysPath 'C:\Windows\system32\drivers\LudashiProtect64.sys'
#
# Must run ELEVATED. sc.exe is often unavailable / blocked, so this uses
# WMI Win32_Service.Delete() plus a registry fallback instead.
# ASCII only (PowerShell 5.1 mis-decodes UTF-8 without BOM).
# =====================================================================
param(
    [Parameter(Mandatory=$true)] [string] $Name,
    [string] $SysPath
)

$ErrorActionPreference = 'Continue'
function Ok($s)   { Write-Host ("  [OK]   " + $s) }
function Bad($s)  { Write-Host ("  [FAIL] " + $s) }
function Note($s) { Write-Host ("  [note] " + $s) }

# ---- elevation check ----
$id  = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr  = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "ERROR: not elevated. Right-click PowerShell -> Run as administrator."
    exit 1
}

# ---- MoveFileEx with MOVEFILE_DELAY_UNTIL_REBOOT ----
$hasNative = $false
try {
    Add-Type -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern bool MoveFileEx(string lpExistingFileName, string lpNewFileName, int dwFlags);
'@ -Name RdNative -Namespace RD -ErrorAction Stop
    $hasNative = $true
} catch { Note "MoveFileEx unavailable" }

# =====================================================================
# ORDER MATTERS. Never delete a .sys while its driver is loaded --
# the kernel holds its own image and will refuse. Correct sequence:
#   1. stop it      2. disable/delete the service     3. reboot
#   4. delete the file
# =====================================================================
Write-Host "=== driver: $Name ==="

$drv = Get-CimInstance Win32_SystemDriver -Filter ("Name='" + $Name + "'") -ErrorAction SilentlyContinue
if (-not $drv) { Note "no Win32_SystemDriver entry named '$Name' (already gone?)" }
else {
    Note ("before: State=" + $drv.State + "  StartMode=" + $drv.StartMode + "  Path=" + $drv.PathName)
    if (-not $SysPath) { $SysPath = ($drv.PathName -replace '^\\SystemRoot\\', "$env:windir\" -replace '^\\?\?\\', '') }
    if ($drv.State -eq 'Running') {
        Bad "driver is RUNNING -- the .sys cannot be deleted until it stops."
        Note "Stop-Service '$Name' -Force  (boot/system-start drivers cannot be unloaded without a reboot)"
        Note "then reboot, then re-run this script."
    }
}

# ---- 1. disable then stop ----
$svc = Get-CimInstance Win32_Service -Filter ("Name='" + $Name + "'") -ErrorAction SilentlyContinue
if ($svc) {
    $r = Invoke-CimMethod -InputObject $svc -MethodName ChangeStartMode -Arguments @{StartMode='Disabled'} -ErrorAction SilentlyContinue
    if ($r -and $r.ReturnValue -eq 0) { Ok "StartMode set to Disabled" } else { Bad ("ChangeStartMode rv=" + $r.ReturnValue) }
    Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    if ((Get-Service -Name $Name -ErrorAction SilentlyContinue).Status -eq 'Stopped') { Ok "stopped" }
}

# ---- 2. delete the service object ----
$svc2 = Get-CimInstance Win32_Service -Filter ("Name='" + $Name + "'") -ErrorAction SilentlyContinue
if ($svc2) {
    $r = Invoke-CimMethod -InputObject $svc2 -MethodName Delete -ErrorAction SilentlyContinue
    if ($r -and $r.ReturnValue -eq 0) { Ok "service object deleted (WMI)" }
    else { Bad ("WMI Delete rv=" + $r.ReturnValue) }
} else { Note "service object absent" }

# ---- 3. registry fallback ----
$reg = 'HKLM:\SYSTEM\CurrentControlSet\Services\' + $Name
if (Test-Path -LiteralPath $reg) {
    Remove-Item -LiteralPath $reg -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $reg) {
        Bad "registry key survives: $reg"
        Note ("manual:  reg delete `"HKLM\SYSTEM\CurrentControlSet\Services\" + $Name + "`" /f")
    } else { Ok "registry key removed" }
}

# ---- 4. delete the .sys ----
function Kill-File($path) {
    if (-not $path)            { return 'no-path' }
    if (-not (Test-Path -LiteralPath $path)) { return 'absent' }

    # 4a plain delete
    Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $path)) { return 'deleted' }

    # 4b ownership + ACL
    & takeown.exe /f "$path" /a 2>&1 | Out-Null
    & icacls.exe  "$path" /grant "*S-1-5-32-544:(F)" /c 2>&1 | Out-Null
    Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $path)) { return 'deleted-after-acl' }

    # 4c LOCK vs POLICY test -- the single most useful diagnostic here.
    #    Rename succeeds but delete fails  =>  not an exclusive lock, it is
    #    security-software POLICY. Move the file out, then rmdir the folder.
    $leaf = Split-Path $path -Leaf
    $dest = Join-Path $env:TEMP ('zz_residue_' + $leaf)
    Move-Item -LiteralPath $path -Destination $dest -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $path)) {
        Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $dest)) { return 'deleted-after-move' }
        return ('moved-to:' + $dest)
    }

    # 4d schedule for the next reboot
    if ($hasNative -and [RD.RdNative]::MoveFileEx($path, $null, 4)) { return 'pending-reboot' }
    return 'failed'
}

if ($SysPath) {
    Write-Host "=== file: $SysPath ==="
    $res = Kill-File $SysPath
    switch -Regex ($res) {
        '^deleted'        { Ok "removed ($res)" }
        '^absent'         { Note "already absent" }
        '^pending-reboot' { Ok "scheduled for deletion on next reboot" }
        '^moved-to:'      { Bad ("not deleted; relocated to " + ($res -replace '^moved-to:','')) }
        '^no-path'        { Note "no file path given" }
        default {
            Bad "NOT deleted. Options:"
            Note "  a) reboot once, then re-run this script"
            Note "  b) Safe Mode:  del /f /a `"$SysPath`""
            Note "  c) temporarily disable the security product's self-protection, then retry"
        }
    }
    if (Test-Path -LiteralPath $SysPath) {
        $dir = Split-Path $SysPath -Parent
        if ((Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue | Measure-Object).Count -eq 0) {
            & cmd.exe /c ("rmdir /s /q `"" + $dir + "`"")
            if (-not (Test-Path -LiteralPath $dir)) { Ok "empty parent directory removed: $dir" }
        }
    }
}

# ---- verify ----
Write-Host "=== verify ==="
$after = Get-CimInstance Win32_SystemDriver -Filter ("Name='" + $Name + "'") -ErrorAction SilentlyContinue
if ($after) { Write-Host ("   driver entry STILL PRESENT  State=" + $after.State + "  StartMode=" + $after.StartMode) }
else        { Write-Host "   driver entry gone" }
if ($SysPath) {
    if (Test-Path -LiteralPath $SysPath) { Write-Host ("   file STILL THERE : " + $SysPath) }
    else                                 { Write-Host ("   file gone        : " + $SysPath) }
}

# ---- reminder ----
Write-Host ""
Write-Host "Also check the self-healing source, or the residue comes back:"
Write-Host "   Get-ChildItem `$env:APPDATA, `$env:LOCALAPPDATA, 'C:\ProgramData' -Filter '*<vendor>*' -Recurse -Depth 2 -EA SilentlyContinue"
Write-Host "Reboot once at the end to flush any pending-reboot deletions."
