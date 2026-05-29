# Live capture findings

Observations from running the included capture tools against a real install:
**NVIDIA App 11.0.7.247** (NVIDIA Telemetry Client 19.5.13.0) on Windows 11.

## Method

- `tools/Watch-NvidiaDns.ps1` — no-admin watcher polling the Windows DNS cache and
  live TCP connections owned by NVIDIA processes while the NVIDIA App was opened and
  clicked through.
- Cross-checked endpoint IP ownership via ARIN RDAP (`rdap.arin.net`).

## What was observed

| Process | Endpoint | Resolved name | Owner (ARIN) | Verdict |
|---|---|---|---|---|
| `NVIDIA App.exe` | `72.25.64.32:443` | `events.gfe.nvidia.com` (DNS cache) | NVIDIA (NET-72-25-64-0-1) | **Telemetry — blocked (safe tier)** |
| `NVIDIA App.exe` / `NVIDIA Overlay.exe` | `72.25.64.2:443` | *(none — no DNS lookup)* | NVIDIA (72.25.64.0/18) | **Telemetry over DoH** |
| `nvcontainer.exe` | `108.157.150.35:443` | `*.cloudfront.net` | Amazon CloudFront | App content/CDN |
| `nvcontainer.exe` | `23.52.42.208:443`, `23.205.249.167:443` | `*.akamaitechnologies.com` | Akamai | Shared CDN (not blocked by default) |

## Key takeaways

1. **`events.gfe.nvidia.com` is actively contacted** by `NVIDIA App.exe` — confirms a
   core safe-tier domain against live traffic.
2. **The App uses DNS-over-HTTPS.** Several connections went to NVIDIA-owned IPs
   (`72.25.64.2`) with **no corresponding entry in the OS DNS cache**, meaning the
   name was resolved over DoH. **A hosts file cannot block these** — which is exactly
   why the repo adds the firewall layer, including the opt-in
   `-BlockNvidiaIpRange` (NVIDIA's `72.25.64.0/18`) that blocks by destination IP.
3. **Akamai/CloudFront are deliberately not blocked by default.** They are shared
   CDNs; blocking them by IP would break unrelated sites. They carry app content, not
   pure telemetry.

## Reproduce it yourself

```powershell
# no admin, no install
pwsh tools/Watch-NvidiaDns.ps1 -Seconds 240
# ... open and click through the NVIDIA App while it runs ...
```

The watcher flags any NVIDIA-owned IPs contacted directly (DoH) and any hostnames not
already in `data/domains.csv`.

> Note: IPs and exact endpoints vary by driver/app version and region. Treat this as a
> snapshot, not a fixed list — re-run the capture on your machine to confirm.
