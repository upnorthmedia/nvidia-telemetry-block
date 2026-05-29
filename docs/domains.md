# Blocked domains

Generated from [`data/domains.csv`](../data/domains.csv). Do not edit by hand.

| Domain | Tier | Category | Breaks function? | Notes |
|---|---|---|---|---|
| `activation.gfe.nvidia.com` | aggressive | activation | yes | GFE activation - may break first-run / sign-in |
| `activation-dc1.gfe.nvidia.com` | aggressive | activation | yes | GFE activation datacenter 1 |
| `assets.nvidiagrid.net` | aggressive | assets | yes | App asset CDN - breaks UI images |
| `images.nvidia.com` | aggressive | assets | yes | NVIDIA image CDN - breaks images |
| `images.nvidiagrid.net` | aggressive | assets | yes | Game art / thumbnail CDN - breaks images |
| `img.nvidiagrid.net` | aggressive | assets | yes | Game art / thumbnail CDN - breaks images |
| `nvidiahk.nvidia.com` | aggressive | assets | yes | Regional NVIDIA host |
| `rds-assets.nvidia.com` | aggressive | assets | yes | App UI asset CDN - breaks images |
| `accounts.nvgs.nvidia.cn` | aggressive | login | yes | Account service (China) - blocking prevents sign-in |
| `accounts.nvgs.nvidia.com` | aggressive | login | yes | Account service - blocking prevents sign-in |
| `login.nvgs.nvidia.cn` | aggressive | login | yes | Login service (China) - blocking prevents sign-in |
| `login.nvgs.nvidia.com` | aggressive | login | yes | Login service - blocking prevents sign-in |
| `ota.nvidia.com` | aggressive | update | yes | Over-the-air updates - breaks auto driver/app updates |
| `ota-downloads.nvidia.com` | aggressive | update | yes | OTA download host - breaks auto updates |
| `nvidia.com.edgesuite.net` | optional | cdn | yes | Akamai SHARED CDN - blocking can break unrelated sites; excluded from generated lists by design |
| `api.commune.ly` | safe | analytics | no | Third-party analytics observed from NVIDIA app |
| `nvidia.telemetry.internet.microsoft.com` | safe | analytics | no | NVIDIA telemetry routed via Microsoft endpoint |
| `nvidia.tt.omtrdc.net` | safe | analytics | no | Adobe Analytics (Omniture) data collection |
| `prod.analytics.nvidia.com` | safe | analytics | no | NVIDIA App analytics backend - confirmed via live capture |
| `events.gfe.nvidia.com` | safe | telemetry | no | GFE event / usage reporting |
| `events-dc1.gfe.nvidia.com` | safe | telemetry | no | GFE event reporting datacenter 1 |
| `gfe.geforce.com` | safe | telemetry | no | GFE backend alias |
| `gfe.nvidia.com` | safe | telemetry | no | GFE backend (usage + telemetry) |
| `gfwsl.geforce.com` | safe | telemetry | no | GFE web service layer |
| `hqemgate07.nvidia.com` | safe | telemetry | no | NVIDIA enterprise telemetry/mail gateway |
| `hqemgate08.nvidia.com` | safe | telemetry | no | NVIDIA enterprise telemetry/mail gateway |
| `hqemgate09.nvidia.com` | safe | telemetry | no | NVIDIA enterprise telemetry/mail gateway |
| `hqemgate10.nvidia.com` | safe | telemetry | no | NVIDIA enterprise telemetry/mail gateway |
| `ls.dtrace.nvidia.com` | safe | telemetry | no | Diagnostic trace / logging service |
| `prod.otel.kaizen.nvidia.com` | safe | telemetry | no | OpenTelemetry collector (NVIDIA App) - confirmed via live capture |
| `services.gfe.nvidia.com` | safe | telemetry | no | GFE services / telemetry backend |
| `telemetry.gfe.nvidia.com` | safe | telemetry | no | GeForce Experience telemetry |
| `telemetry.nvidia.com` | safe | telemetry | no | Primary NVIDIA telemetry collection endpoint |
| `telemetry-dc1.gfe.nvidia.com` | safe | telemetry | no | GFE telemetry datacenter 1 |
| `telemetry-dce.gfe.nvidia.com` | safe | telemetry | no | GFE telemetry (data collection edge) |
