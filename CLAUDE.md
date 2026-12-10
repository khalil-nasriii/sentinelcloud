# SentinelCloud: working rules for Claude

- Local-first lab on Windows 11 + WSL2 (Ubuntu 24.04) + Docker Desktop (the only Docker daemon) + k3d.
- Work one milestone at a time. Each change must be small and independently testable.
- Never claim a component works until it has been tested. Store evidence in tests/<milestone>/.
- No secrets in Git. Provide *.example files only. Vault unseal keys stay outside the repo.
- Services bind to 127.0.0.1 only. Never expose anything publicly.
- Security demos run only inside the isolated lab, never against third-party systems.
- Ask before: deleting data, resetting or destroying clusters, changing Windows settings, or system-level installs.
- Pin tool versions and record the reasons in docs/versions.md.
- End each session with: completed work, modified files, tests, open issues and the exact next step.
