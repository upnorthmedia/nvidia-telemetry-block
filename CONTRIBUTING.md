# Contributing

Thanks for helping keep the NVIDIA telemetry blocklist accurate.

## The golden rule: edit the CSV, not the generated files

[`data/domains.csv`](data/domains.csv) is the **single source of truth**. Everything
in `block/` and `docs/domains.md` is generated from it. Never hand-edit those.

After editing the CSV, regenerate the artifacts:

```powershell
pwsh tools/Generate-Artifacts.ps1
```

CI runs `tools/Generate-Artifacts.ps1 -Check` and fails if the committed artifacts
are out of sync, so always regenerate before opening a PR.

## CSV columns

| Column | Values | Meaning |
|---|---|---|
| `domain` | hostname | The endpoint to block |
| `tier` | `safe` / `aggressive` / `optional` | `safe` = telemetry/analytics (never breaks the app); `aggressive` = login/OTA/assets (may break things); `optional` = documented but excluded from generated lists (e.g. shared CDNs that would break unrelated sites) |
| `category` | `telemetry` / `analytics` / `login` / `activation` / `update` / `assets` / `cdn` | Grouping shown in comments and docs |
| `breaks` | `yes` / `no` | Whether blocking it breaks NVIDIA functionality |
| `notes` | free text | One-line description; keep it short, no commas-in-the-middle issues (quote if needed) |

## Adding a domain

1. **Verify it's really NVIDIA telemetry** using
   [`docs/capture-methodology.md`](docs/capture-methodology.md). Please don't add
   domains from a list you found without checking — include how you verified it in
   the PR (e.g. a Process Monitor screenshot showing the owning process).
2. Add a row to `data/domains.csv` with the correct `tier` and `breaks`.
3. Run `pwsh tools/Generate-Artifacts.ps1`.
4. Commit the CSV **and** the regenerated artifacts together.

## Credits

This list was seeded from public community work, including:

- [ravetank/nvidia-telemetry-blocklist](https://github.com/ravetank/nvidia-telemetry-blocklist)
- [Blu3Squirr3l/nvidia-blocklist](https://github.com/Blu3Squirr3l/nvidia-blocklist)
- [StevenBlack/hosts #945](https://github.com/StevenBlack/hosts/issues/945)
- [Federico Dossena — disabling NVIDIA telemetry](https://fdossena.com/?p=nvtelemetry/i.md)
