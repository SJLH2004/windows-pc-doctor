# Symptom index

Quick lookup from symptom to likely cause and the confirming query.

| Symptom | Likely cause | Confirm with |
|---|---|---|
| General lag, everything feels heavy | Too many third-party kernel filter drivers | `Get-CimInstance Win32_SystemDriver \| ? State -eq Running` — more than ~10 non-Microsoft is significant |
| Lag that appeared after installing a "PC master" / AV tool | Its minifilter intercepting all I/O and packets | Match driver names in `driver-residue.md` |
| Explorer freezes, right-click hangs | Shell extension DLL loaded by `explorer.exe` | `Get-Process explorer \| % { $_.Modules }` |
| Explorer freezes on specific file types | Thumbnail / preview handler from a third party | Check shell extensions under `HKCR\*\shellex` |
| `backgroundTaskHost.exe` crashing repeatedly (Event 1000) | Broken UWP app or shortcut registration, **not** a driver | Filter Application log for Id 1000, group by process name |
| Sudden reboot without warning | Kernel-Power 41 = power loss or a kernel bugcheck | `Get-WinEvent -FilterHashtable @{LogName='System';Id=41}` |
| Slow boot | Boot-start drivers plus heavy scheduled tasks | `Win32_SystemDriver` where `StartMode -eq 'Boot'`, plus non-Microsoft scheduled tasks |
| Store cannot install anything | `hosts` poisoning, DNS pollution, or a disabled dependency service | See `store-and-network.md` |
| Store error `0x800703F0` | `licensing.mp.microsoft.com` unreachable (hosts) | `Get-Content ...\etc\hosts` |
| Store error `0x80072EE2` | Certificate subject-name mismatch, not a real timeout | `curl.exe --max-time 12 <url>` |
| Defender shows "off" after uninstalling an AV | A stale Security Center registration still reports itself enabled | `root\SecurityCenter2` AntiVirusProduct list; see `driver-residue.md` |
| Defender off while another AV is installed | Correct behaviour — Windows yields to a registered third-party AV | `Get-MpComputerStatus` plus the registered AV list |
| Repeated `Schannel 36871` | Benign UWP sandbox TLS noise | Read `SSPI 客户端进程` in the full message |
| `DISM /RestoreHealth` frozen at a fixed % | WinHTTP ignoring the proxy; CDN stalled | `CBS.log` shows `DownloadProgress` stuck at a constant with CPU 0 |
| High `Dwm` / `ShellExperienceHost` CPU | Compositor struggling, often GPU driver or HDR + high refresh | Check `Get-PhysicalDisk` is irrelevant here; check GPU driver date |
| Network slow only in browsers | Proxy or DNS, not drivers | Compare `Resolve-DnsName` across resolvers |

## Judgement notes

- **Count drivers before blaming software.** The number of installed kernel
  filters is a strong, cheap signal; individual driver profiling is not.
- **Never conclude "driver X is broken" from an event log alone.** Correlate:
  does the symptom timeline match the driver's install date
  (`Win32_SystemDriver` has no install date — use the `.sys` file's
  `LastWriteTime`, as in `TxArp6.sys` dated 2011 still loading in 2026).
- **A driver being old is suspicious even when it is not broken.** A 2011 ARP
  firewall filter on a Windows 11 23H2 machine is pure risk with no benefit.
- **State which findings are harmless.** Users trust a report that admits what
  does not need fixing far more than one that lists twenty "problems".
