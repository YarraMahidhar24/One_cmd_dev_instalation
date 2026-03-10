# dev-bootstrap (Windows)

Production-grade, modular Windows developer environment bootstrap system built with PowerShell and Chocolatey.

This repository is designed to be:
- **Modular**: developers choose which stacks to install (Core, Languages, Databases, DevOps, Cloud, AI/ML, Frontend).
- **Scalable**: tool lists live in JSON configs so teams can grow/maintain modules without editing script logic.
- **Safe**: idempotent installs with checks, error handling, and logging.

## What it installs (modules)

- **Core Development Tools**: Git, VS Code, Windows Terminal, 7zip, Postman
- **Programming Languages + Backend Frameworks**:
  - Languages: Python, OpenJDK (Temurin), Node.js (LTS), Go, Rust, .NET SDK
  - Frameworks: Django, FastAPI, Spring Boot (best-effort), Express.js (generator)
- **Frontend Development**: React, Angular, Vue, Bootstrap (via npm global tooling/packages)
- **Databases**: PostgreSQL, MySQL, MongoDB, Redis
- **DevOps Tools**: Docker Desktop, kubectl, Terraform, Helm
- **Cloud CLIs**: AWS CLI, Azure CLI, Google Cloud CLI
- **AI / ML**: TensorFlow, PyTorch (pip-based; see notes below)

## Prerequisites

- Windows 10/11
- PowerShell 5.1+ (PowerShell 7 recommended)
- Internet access (Chocolatey + packages)
- **Administrator PowerShell** recommended (some Chocolatey packages require elevation)

## Install / Run

From the repository root:

```powershell
# If scripts are blocked for this session
Set-ExecutionPolicy -Scope Process Bypass -Force

# Interactive module selection
.\scripts\bootstrap.ps1
```

You can also run the installer directly (same behavior):

```powershell
.\scripts\installer.ps1
```

Non-interactive (automation-friendly):

```powershell
# Install everything
.\scripts\bootstrap.ps1 -All -Yes

# Install only selected modules
.\scripts\bootstrap.ps1 -Modules core,languages,devops -Yes

# Dry run (prints actions only)
.\scripts\bootstrap.ps1 -All -DryRun
```

Logs are written to `%TEMP%\dev-bootstrap\` by default (override via `-LogPath`).

## How it works

- `scripts\bootstrap.ps1` provides the interactive menu and orchestrates module installs.
- `scripts\installer.ps1` contains reusable functions for:
  - Ensuring Chocolatey is present
  - Installing Chocolatey packages with safe checks
  - Installing npm global packages with safe checks
  - Installing pip packages with safe checks
  - Structured logging and error handling
- Module definitions live in `configs\*.json`.

## How to add new tools / modules

### Add tools to an existing module

Edit the corresponding config file in `configs\`.

- Chocolatey packages go in `"packages"` (array of Chocolatey package IDs).
- npm global packages go in `"npmPackages"`.
- pip packages go in `"pipPackages"`.

Example:

```json
{
  "name": "core",
  "description": "Core development tools",
  "packages": ["git", "vscode"],
  "npmPackages": [],
  "pipPackages": []
}
```

### Add a new module

1. Create a new `configs\<module>.json` file using the same schema.
2. Add the module entry to the `$AvailableModules` list in `scripts\bootstrap.ps1`.

## Notes / caveats

- **AI/ML packages** (`tensorflow`, `torch`, etc.) are installed via `pip`. Many teams prefer per-project virtual environments. Consider using `venv`/`conda` for real projects and treat this module as an optional convenience.
- **Spring Boot**: Chocolatey package availability may vary by environment. The bootstrap tries best-effort installation and logs failures without stopping the entire run.

## License

MIT — see `LICENSE`.
