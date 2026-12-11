# M6 evidence: GitHub Actions and Trivy (local part)

Raw outputs, not edited, except that long Trivy tables of clean packages are filtered in `ci-local.txt`.
A failed first attempt is kept, with its cause.

| File | What it proves |
|---|---|
| `ci-tools.txt` | actionlint and hadolint installed from `tools.yml` with sha256 verification, no sudo (`scripts/ci-tools.sh`, the same installer CI uses) |
| `build.txt` | the test image installs **hash-locked** dependencies (`--require-hashes --no-deps`); ruff clean; **43 passed** |
| `lockfile.txt` | `make lock` is reproducible (identical lock after a re-run). Tamper test: changing a package's hashes stops the build with `THESE PACKAGES DO NOT MATCH THE HASHES`. **First attempt was wrong:** it changed one hash line, but pip accepts any of a package's listed hashes (one per wheel/sdist), so that build passed. The test now replaces all of the package's hashes. |
| `gate-hr-api.txt` | the HR runtime image **passes** the gate: 0 fixable HIGH/CRITICAL, no secrets. 47 HIGH in Debian base packages have no fix and are reported, not blocking (ADR 0005 §2) |
| `gate-vulnerable-demo.txt` | the deliberately vulnerable demo image **fails** the gate: 9 fixable HIGH (jinja2 2.10, urllib3 1.24.1 and setuptools 70.3.0 from the base image's own pip), exit 1 |
| `sbom-hr-api.cdx.json` | CycloneDX SBOM of the HR image (116 components) |
| `ci-local.txt` | `make ci`: gitleaks over all commits (no leaks), actionlint, hadolint, `tofu fmt`/`validate` (6 stages), `helm lint` (dev+prod), 36/36 Kyverno tests, unit tests, gate pass, negative gate test |
| `secrets-scan.txt` | gitleaks over the full history **after** the M6 commit, plus the working tree |

## Not tested yet (needs GitHub)
- The workflow running on GitHub's runners (only linted with actionlint here; shellcheck of `run:` blocks happens
  on the runner, where shellcheck is installed).
- Push to GHCR, cosign keyless signing, SBOM attestation, `cosign verify` with the workflow identity.
- SARIF upload to code scanning, Dependabot PRs.

Run locally: `make ci-tools` once, then `make ci`.
