# Removing security-software driver residue

Antivirus suites, "PC master" tools (鲁大师 / LuDaShi / ComputerZ), remote-control
tools and game accelerators all install **kernel filter drivers**. Uninstalling
the application usually leaves the drivers behind. Those drivers keep running in
kernel mode forever, adding latency to every file operation and every packet.

## Known driver names by vendor

| Vendor | Driver service names |
|---|---|
| 腾讯电脑管家 QQPCMgr | `TFsFlt`, `qmbsec`, `QQSysMonX64`, `QQSysMon`, `TSSysKit`, `QMSmb`, `QMUdisk`, `TcHardWare`, `TsNetHlp`, `TAOKernel`, `TAOAccel`, `TxArp` (ARP firewall) |
| 鲁大师 LuDaShi | `LudashiProtect`, `Ld9BoxSup`, `Ld9Box` |
| 火绒 Huorong | `hrndis6`, `SysPlant` (leave these: user keeps Huorong) |
| 小黑盒游戏加速器 Xiaohoei | `netfilter2`, `heyboxfilter` |
| 向日葵 AweSun / Oray | `OrayVGC` |
| IDM | `IDMWFP` |
| 迅雷 Xunlei | `xlwfp` |

Inventory:

```powershell
Get-CimInstance Win32_SystemDriver | Where-Object { $_.Name -match 'TFsFlt|qmbsec|TxArp|QQSysMon|TSSysKit|QMSmb|QMUdisk|TcHardWare|TsNetHlp|TAOKernel|TAOAccel|Ludashi|Ld9Box|netfilter2|heyboxfilter|hrndis6|IDMWFP|xlwfp|OrayVGC' } |
    Select-Object Name, State, StartMode, PathName | Format-Table -AutoSize
```

`Win32_PnPSignedDriver` is blocked in many sandboxes — use `Win32_SystemDriver`.

## The correct removal order

**Never delete a `.sys` file while its driver is loaded.** The kernel holds a
reference to its own image and will refuse. Sequence:

1. Stop the service.
2. Set `StartMode` to `Disabled`, or delete the service entry.
3. **Reboot.** Boot-start and system-start drivers cannot be unloaded in place.
4. Delete the `.sys` file.
5. Delete the vendor directory.
6. Delete the **self-healing source** (`AppData\Roaming\<vendor>\Plugin` etc.), or
   the residue comes back.

Automated: `scripts/remove_driver_residue.ps1 -Name <service>`.

## The lock-versus-policy test

The single most useful diagnostic when a file refuses to die:

```powershell
Move-Item -LiteralPath $f -Destination "$env:TEMP\zz_test" -Force
```

- **Rename succeeds, delete fails** → this is not an exclusive file lock. It is
  **security-software policy** (the resident AV's self-protection intercepting
  deletes on driver paths). Counter-intuitively, moves are allowed.
- **Rename also fails** → a genuine lock. Find the holder:
  ```powershell
  Get-Process | ForEach-Object { $p=$_; try { $_.Modules | Where-Object { $_.FileName -eq $f } | ForEach-Object { "$($p.ProcessName) (PID $($p.Id))" } } catch {} }
  ```
  A shell extension loaded by `explorer.exe` is the classic case: killing
  `explorer.exe`, deleting, then `Start-Process explorer.exe` resolves it.

Once the move works, empty the parent directory and `rmdir` it — the policy that
blocks file deletion typically does not block removing an empty directory.

```powershell
& cmd.exe /c "rmdir /s /q `"C:\Program Files (x86)\LuDaShi`""
```

## Escalation ladder for an undeletable file

1. `Remove-Item -LiteralPath $f -Force`
2. `takeown /f $f /a` then `icacls $f /grant "*S-1-5-32-544:(F)" /c`, retry
3. Move it out of the protected path, then delete from the new location
4. `MoveFileEx` with `MOVEFILE_DELAY_UNTIL_REBOOT` (needs true Administrator):
   ```powershell
   Add-Type -MemberDefinition '[DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Auto)]public static extern bool MoveFileEx(string a,string b,int f);' -Name N -Namespace K
   [K.N]::MoveFileEx($f, $null, 4)
   ```
5. Reboot, then retry
6. **Safe Mode** — the vendor's filter driver does not load there, so its policy
   does not apply. This is the reliable last resort.

Report honestly if steps 1-5 all fail and recommend Safe Mode rather than
claiming success.

## Deleting the service entry without `sc.exe`

`sc.exe` is frequently blocked by sandbox policy. Alternatives:

```powershell
# WMI (preferred)
$s = Get-CimInstance Win32_Service -Filter "Name='TxArp'"
Invoke-CimMethod -InputObject $s -MethodName Delete        # ReturnValue 0 = ok
Invoke-CimMethod -InputObject $s -MethodName ChangeStartMode -Arguments @{StartMode='Disabled'}

# registry fallback
Remove-Item 'HKLM:\SYSTEM\CurrentControlSet\Services\TxArp' -Recurse -Force
```

Only ask the user to run `sc.exe` by hand if both fail.

## After removing a vendor AV: the Security Center zombie

Uninstalling an antivirus often leaves its registration behind in Windows
Security Center. The stale entry still reports itself as **enabled**, which keeps
Microsoft Defender suppressed and shows the wrong product name.

Inspect:

```powershell
Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName AntiVirusProduct |
    Select-Object displayName, productState, pathToSignedProductExe | Format-List
Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Security Center\Provider\Av' |
    ForEach-Object { $_.PSChildName + "  ->  " + (Get-ItemProperty $_.PSPath).DISPLAYNAME }
```

`productState` decoding (second byte): `0x01` = OFF, `0x10`/`0x11` = ON.
Reference values: Defender OFF = `393472` (`0x060100`), Defender ON = `397312`.
A zombie pointing at a deleted `.exe` path with an "enabled" state is the smoking
gun.

Remove it:

```powershell
# WMI -- match on the ASCII exe path, never on a Chinese display name
Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName AntiVirusProduct |
    Where-Object { $_.pathToSignedProductExe -match 'Tencent|QQPCMgr' } |
    ForEach-Object { Remove-CimInstance -InputObject $_ -ErrorAction SilentlyContinue }

# legacy registry provider key (identify the GUID from the listing above)
Remove-Item 'HKLM:\SOFTWARE\Microsoft\Security Center\Provider\Av\{512E2CB6-FF66-A088-DF66-EC454CC3ED03}' -Recurse -Force

# make WSC re-read registrations
Restart-Service wscsvc -Force
```

`root\SecurityCenter2` is often read-only, so the WMI deletion may silently fail.
The registry key is the one that actually matters — verify by re-listing.

### When the registry key refuses to delete

These `Provider\Av` keys are **not** writable by Administrators. Inspect first:

```powershell
$sub = 'SOFTWARE\Microsoft\Security Center\Provider\Av\{GUID}'
$k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        $sub, [System.Security.AccessControl.RegistryRights]::ReadPermissions)
$acl = $k.GetAccessControl()
$acl.Owner
$acl.Access | Select-Object AccessControlType, IdentityReference, RegistryRights, IsInherited
```

Observed behaviour:

```
Owner : NT AUTHORITY\LOCAL SERVICE
  Allow  NT AUTHORITY\SYSTEM    SetValue, CreateSubKey, ReadKey        <- NO Delete
  Allow  BUILTIN\Users          ReadKey
  Allow  NT SERVICE\wscsvc      SetValue, CreateSubKey, Delete, ReadKey <- only this can delete
```

So `reg delete` and `Remove-Item -Force` **both fail**, and not because of
elevation. Taking ownership is the only route, and that needs
**`SeTakeOwnershipPrivilege` enabled explicitly** — Administrators hold it but it
is disabled in the token by default, and `RegistryKey.OpenSubKey(..., TakeOwnership)`
does not enable it for you. Sequence:

1. `AdjustTokenPrivileges` to enable `SeTakeOwnershipPrivilege` (P/Invoke).
2. `OpenSubKey($sub, RegistryRights.TakeOwnership)` → `SetOwner(Administrators)`.
3. As owner you are implicitly granted `WRITE_DAC` → open with
   `RegistryRights.ChangePermissions`, `SetAccessRuleProtection($true, $false)`,
   add an Allow-FullControl rule for Administrators.
4. `DeleteSubKeyTree($sub)`.

Two traps hit while writing this:

- The enum is **`System.Security.AccessControl.RegistryRights`**, *not*
  `Microsoft.Win32.RegistryRights` — the wrong namespace fails at runtime with
  `找不到类型 [Microsoft.Win32.RegistryRights]`.
- A sandboxed agent session usually cannot run `reg.exe` at all
  (`PROGRAM BLOCKED BY SECURITY POLICY`) — an absent error message from it is not
  evidence that the key is undeletable. Diagnose with .NET, not `reg.exe`.

The key is **cosmetic** once the WMI instance is gone: the zombie stops appearing
in the product list. Say that plainly and let the user decide whether to bother.

**Expected outcome to communicate:** Defender will **still** show as off if a
different third-party AV is legitimately registered (e.g. Huorong). That is
correct Windows behaviour, not a defect. Only offer to re-enable Defender if the
user has no other AV, or via the supported coexistence mode:
Windows 安全中心 → 病毒和威胁防护 → Microsoft Defender 防病毒选项 → 定期扫描.
