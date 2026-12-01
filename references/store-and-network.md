# Microsoft Store / UWP and network fault forensics

## Error codes lie

| Code | Nominal meaning | Actual cause seen in practice |
|---|---|---|
| `0x80072EE2` | "timeout" | Usually **TLS certificate subject-name mismatch** (`SEC_E_WRONG_PRINCIPAL`) — a CDN presenting the wrong certificate, so the handshake aborts and the client reports a timeout |
| `0x800703F0` | "license manager failure" | The Store cannot reach `licensing.mp.microsoft.com`, most often because `hosts` points it at a dead IP |
| `0x80073CF9` / `0x80073D02` | install failed / package in use | Stale staging, or `AppXSvc` not running |
| `0x80070422` | service disabled | A dependency service is disabled — check `wuauserv`, `AppXSvc`, `InstallService` |

## Diagnostic order (always this order)

**1. `hosts` file.** The most common self-inflicted breakage. A stale
`licensing.mp.microsoft.com -> <dead IP>` line kills Store licensing on its own.

```powershell
Get-Content "$env:windir\System32\drivers\etc\hosts" | Where-Object { $_.Trim() -and $_ -notmatch '^\s*#' }
```

Compare against a trustworthy resolver:

```powershell
Resolve-DnsName licensing.mp.microsoft.com -Server 1.1.1.1
curl.exe --max-time 12 https://licensing.mp.microsoft.com
```

`curl` reports `SNI or certificate check failed` when the certificate is wrong —
much more informative than the Store's own error.

**2. DNS.** Query several resolvers in parallel; disagreement means pollution.

```powershell
foreach ($d in @('114.114.114.114','223.5.5.5','119.29.29.29','1.1.1.1','8.8.8.8')) {
    Write-Host "-- $d"
    (Resolve-DnsName dl.delivery.mp.microsoft.com -Server $d -ErrorAction SilentlyContinue).IPAddress
}
```

**3. The certificate actually presented.** A Microsoft host returning a
`*.cdn.myqcloud.com` or ZTE `CN=content` certificate means the local ISP or a CDN
node is hijacking. Switching DNS may not help; a system proxy does.

**4. Proxy.** Windows Update and the Store use WinHTTP, which **ignores the user
proxy**. `DISM /Online /RestoreHealth` hangs at a fixed percentage with CPU at 0
for exactly this reason. Fix with `netsh winhttp set proxy 127.0.0.1:7890` or an
ISO source:

```powershell
DISM /Online /Cleanup-Image /RestoreHealth /Source:D:\sources\install.wim /LimitAccess
```

For a purely local integrity check, use `sfc /scannow` — no network at all.

## Repair sequence

```powershell
# 1 back up and clean hosts
$h = "$env:windir\System32\drivers\etc\hosts"
Copy-Item $h "$h.bak" -Force
(Get-Content $h) | Where-Object { $_ -notmatch 'licensing\.mp\.microsoft\.com' } |
    Set-Content $h -Encoding ASCII

# 2 switch to clean resolvers
Set-DnsClientServerAddress -InterfaceAlias "WLAN" -ServerAddresses ("223.5.5.5","119.29.29.29")
ipconfig /flushdns

# 3 reset the Store
wsreset.exe
```

Cleaning `hosts` is usually the decisive step: once licensing resolves, the Store
works even while the download CDN still serves a mismatched certificate.

## Prerequisites checklist

```powershell
Get-Service AppXSvc, ClipSVC, InstallService, TokenBroker, wuauserv |
    Select-Object Name, Status, StartType | Format-Table -AutoSize
```

All must be able to run. `wuauserv` may be Stopped but must **not** be Disabled.
`NoAutoUpdate=1` must not be set.

## Benign Store noise

Numerous `ID 2004 / RegistryHelper` errors in the Store operational log are
registry probes that simply miss. They do not indicate a fault. Say so instead of
chasing them.

## The Schannel 36871 trap

`Event 36871` from source `Schannel`, status `10013` / `0x80090322`, tens per
hour, looks alarming and is almost always **UWP/AppContainer sandbox TLS
credential failure** — pure noise.

Read the full message; the `SSPI 客户端进程` field names the culprit:

```powershell
(Get-EventLog -LogName System -Source Schannel -Newest 50).Message
```

When it names `backgroundTaskHost`, `FileCoAuth`, `StartMenuExperienceHost`,
`SearchHost`, `LockApp`, `Widgets`, `SystemSettings`, `OfficeC2RClient`, or an
input-method component (e.g. `SGTool`), stop — this has nothing to do with
network filter drivers or antivirus. Do not disable a user's game accelerator or
AV based on this event alone; this exact mistake has been made before and had to
be retracted.
