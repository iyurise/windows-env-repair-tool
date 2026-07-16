# Windows Environment Repair Tool

[简体中文](README.md) · [Architecture](docs/ARCHITECTURE.md) · [Release process](docs/RELEASING.md)

A safe, offline environment-variable scanner and repair tool for Windows 10 and Windows 11. It inspects the machine on which it runs, presents a repair plan, creates a complete backup, and applies only user-confirmed changes.

## Highlights

- Works with the built-in Windows PowerShell 5.1.
- Scans both machine-level and user-level variables.
- Cleans empty, duplicate, and unnecessarily quoted `Path` entries.
- Restores missing Windows core paths and checks `ComSpec`, `PATHEXT`, `TEMP`, and `TMP`.
- Detects verified installations of common developer tools before suggesting changes.
- Reports missing local directories without deleting them by default.
- Preserves registry value kinds in JSON backups and supports rollback.
- Runs fully offline and never uploads system information.
- Includes CI checks that prove test runs do not change persistent environment variables.

## Quick start

1. Download the latest ZIP and checksum from [Releases](https://github.com/iyurise/windows-env-repair-tool/releases).
2. Verify the checksum and extract the whole archive.
3. Double-click `环境变量修复工具.bat`.
4. Review the scan and proposed changes.
5. Type uppercase `YES` only when you are ready to apply them.

## Command-line modes

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode Scan
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode Repair
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode Restore
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode SelfTest
```

Run the complete local validation with:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-EnvironmentRepair.ps1
```

## Security

The tool separates safe repairs, verified suggestions, and aggressive cleanup. Aggressive cleanup is disabled by default. Every write operation is preceded by a complete environment backup. See [SECURITY.md](SECURITY.md) and [the architecture document](docs/ARCHITECTURE.md) for details.

## License

MIT. See [LICENSE](LICENSE). The software is provided “as is”, without warranty of any kind.

