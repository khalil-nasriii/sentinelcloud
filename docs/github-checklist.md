# GitHub checklist

State on 2026-12-11, evening: the repository is public at **https://github.com/khalil-nasriii/sentinelcloud**,
CI has run green on GitHub, and Argo CD deploys from it. Steps 1, 2, 4, 5 and 6 are done; 3, 7 and 8 are open.

## Before the push (verified locally)
- [x] gitleaks over the full history and the files at HEAD: no leaks (`make secrets-scan`, after every commit).
  `scripts/publish-github.sh` scans a `git archive HEAD` snapshot, not the folder: the folder also holds
  git-ignored state (`.state/*.tfstate`) with lab secrets that are never pushed, and a folder scan stopped on
  them (found 2026-12-11 before the first publish; fixed).
- [x] No secrets in the repository: generated passwords, unseal keys, kubeconfigs and certificates live in
  `~/.sentinelcloud/` (mode 0600); `.gitignore` blocks `*.env`, keys, certificates, kubeconfigs, tfstate.
- [x] CI workflow linted (actionlint), actions pinned to commit SHAs, the whole pipeline run locally (`make ci`).
- [x] Every OpenTofu stage passes `tofu fmt` and `tofu validate` (`make validate`).
- [x] `make gitops-repo URL=...` dry-run tested in a throwaway worktree (`tests/m10/gitops-repo-dry-run.txt`).

## Author e-mail (decided: history kept)
The owner published with the plain command: the 60 commits before the publish keep the placeholder
`nasri@pexa.localdomain` (not a real address); later commits use the GitHub noreply address. The hashes quoted in
the docs (e.g. the incident fix `41dbe60`) are valid on GitHub.

## Steps
1. [x] `gh auth login` (owner, 2026-12-11 20:17Z).
2. [x] `scripts/publish-github.sh` (owner, 20:18Z): gitleaks clean over 60 commits, pushed. **Bug:** the script
   took the repository name from `$NAME`, which WSL sets to the host name, so it created `khalil-nasriii/PEXA`.
   Renamed to `sentinelcloud` with the owner's approval (GitHub redirects the old URL); the script now reads
   `REPO_NAME` (commit `c01a76f`).
3. [ ] GitHub settings (owner): Actions -> General -> Workflow permissions: read (the workflow requests
   `packages: write` and `id-token: write` itself); branch protection on `main` (require the CI checks).
   Dependabot already runs (three update jobs ran green after the push).
4. [x] First CI run: the run for the first push was cancelled by the next push (`concurrency: cancel-in-progress`,
   by design); the run for `c01a76f` passed all five jobs, including GHCR push, cosign keyless signing and the
   SBOM attestation: https://github.com/khalil-nasriii/sentinelcloud/actions/runs/48867816289
5. [x] Signature and SBOM attestation verified from the PC without a registry login (so the GHCR package is
   publicly pullable); a wrong signer identity is refused: [tests/github/cosign-verify.txt](../tests/github/cosign-verify.txt).
6. [x] Argo CD reads GitHub: `make gitops-repo`, commit, push; stage 70 now opens repo-server HTTPS egress by
   itself when the source is GitHub; `make gitops-push` pushes to GitHub and keeps the in-cluster mirror in step
   as a fallback. `make test-m7`: 43/43 ([tests/github](../tests/github)). The full rebuild then installed Argo CD
   straight from GitHub ([tests/rebuild-final](../tests/rebuild-final/README.md)).
7. [ ] Activate image-signature admission: run the GHCR images in the cluster (values `image.repository`), then
   turn `kubernetes/policies/stubs/verify-image-signatures.yaml` into a real policy for
   `ghcr.io/khalil-nasriii/hr-api` and test that an unsigned image is refused.
8. [ ] Record a demo video following [docs/demo-script.md](demo-script.md) and add screenshots
   ([screenshots/README.md](../screenshots/README.md)).
