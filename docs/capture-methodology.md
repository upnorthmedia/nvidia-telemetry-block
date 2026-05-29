# Capture methodology — verify NVIDIA telemetry yourself

NVIDIA changes endpoints over time, so the blocklist should be **verified against
live traffic**, not just copied. Here are several ways to do that, from easiest to
most thorough. All are read-only observation — they don't change anything.

## Quick path: the included scripts

This repo ships two turnkey capturers in [`../tools`](../tools):

| Script | Admin? | Install? | What it does |
|---|---|---|---|
| `Watch-NvidiaDns.ps1` **(recommended)** | No | No | Polls the DNS cache + live NVIDIA TCP connections, accumulates every NVIDIA hostname/endpoint, flags any not in `data/domains.csv`. Reliable and fast. |
| `Capture-NvidiaTraffic.ps1` (via `Run-Capture.bat`) | Yes | Process Monitor | Headless Procmon capture → CSV → unique hostnames contacted by NVIDIA processes, with `[NEW]` flags. See the Procmon gotchas below. |

> **Start with `Watch-NvidiaDns.ps1`.** It needs no admin and no install, and it
> captures the network picture directly — including connections the App makes over
> DNS-over-HTTPS straight to NVIDIA IPs (which a hosts file can't block). The Procmon
> path is heavier and has two gotchas:
>
> - **Network events must be enabled in Procmon.** There is no command-line flag for
>   it; if the Network class is off, the capture contains file/registry activity but
>   **no connections** (the script now detects this and tells you). Enable it via the
>   globe icon on the Procmon toolbar ("Show Network Activity") so it persists.
> - **Procmon's CSV export is UTF-16 and can be hundreds of MB.** Keep captures short
>   (`-Seconds 60`) so the export stays fast.

```powershell
# no admin, no install
pwsh tools/Watch-NvidiaDns.ps1 -Seconds 240

# thorough (elevated): double-click tools/Run-Capture.bat, or:
.\tools\Capture-NvidiaTraffic.ps1 -Seconds 180
```

The sections below explain the underlying techniques (and full-payload tools).

The relevant NVIDIA processes to watch (paths on a typical modern NVIDIA App install):

```
C:\Program Files\NVIDIA Corporation\NvContainer\nvcontainer.exe       <- hosts the telemetry plugin
C:\Program Files\NVIDIA Corporation\NvTelemetry\                      <- NvTelemetryAPI64.dll, NvTelemetryBridge64.dll
C:\Program Files\NVIDIA Corporation\NVIDIA App\CEF\NVIDIA app.exe     <- the app UI (Chromium/CEF)
NVDisplay.Container.exe                                               <- display container service
```

On older GeForce Experience installs you'll also see a standalone
`NvTelemetryContainer.exe`.

---

## 1. Process-attributed connections (recommended) — Process Monitor

[Process Monitor (Sysinternals)](https://learn.microsoft.com/sysinternals/downloads/procmon)
shows *which process* makes *which connection* — the cleanest proof a domain is NVIDIA's.

1. Launch `Procmon.exe` as admin.
2. **Filter** → add rules:
   - `Process Name` `is` `nvcontainer.exe` → Include
   - `Process Name` `is` `NVIDIA app.exe` → Include
   - `Process Name` `is` `NvTelemetryContainer.exe` → Include
   - `Operation` `is` `TCP Connect` → Include
   - `Operation` `is` `UDP Send` → Include
3. Open / use the NVIDIA App (sign in, open a game's settings, etc.) to provoke traffic.
4. The **Path** column shows `host:port`. Right-click → *Include 'Path'* to collect them.
5. Resolve any IPs to names: `Resolve-DnsName <ip>` in PowerShell, or note the SNI in step 3.

Add any newly observed hostnames to `data/domains.csv` with the right tier.

---

## 2. Full packet / TLS SNI — Wireshark

[Wireshark](https://www.wireshark.org/) sees everything on the wire. Even though
telemetry is HTTPS, the **TLS SNI** (server name) is sent in the clear during the handshake.

Useful display filters:

```
tls.handshake.extensions_server_name contains "nvidia"
tls.handshake.extensions_server_name contains "geforce"
dns.qry.name contains "nvidia"
```

`Statistics → Conversations → TCP` gives you the remote IPs; cross-reference with the
DNS queries to get hostnames. Capture while signing in and browsing the app.

---

## 3. HTTPS URLs and payloads — Fiddler / mitmproxy

To see full request URLs (and what data is being sent), use an intercepting proxy
with its root certificate trusted:

- [Fiddler Classic](https://www.telerik.com/fiddler) — enable *Decrypt HTTPS traffic*.
- [mitmproxy](https://mitmproxy.org/) — `mitmweb`, then point the system proxy at it.

Filter for `nvidia`, `geforce`, `nvgs`, `omtrdc`, `commune`, `nvidiagrid`. Note that
some NVIDIA components use certificate pinning and may simply fail rather than show
traffic through the proxy — that's fine; rely on methods 1 and 2 for those.

---

## DNS-only quick check (no extra tools)

Point a suspect domain at a local dead-end and watch what complains:

```powershell
# Temporarily resolve a domain to localhost and see if the app errors / retries
Add-Content $env:WINDIR\System32\drivers\etc\hosts "127.0.0.1 telemetry.gfe.nvidia.com"
ipconfig /flushdns
# ...use the app, then remove the line and flush again
```

Or simply confirm a block is live after applying this tool:

```powershell
Resolve-DnsName telemetry.nvidia.com   # should return 0.0.0.0 when blocked
```

---

## Feeding results back

1. Add/adjust rows in `data/domains.csv`.
2. `pwsh tools/Generate-Artifacts.ps1`
3. Open a PR describing how you verified each new domain (see `CONTRIBUTING.md`).
