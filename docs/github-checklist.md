# GitHub-ready checklist

State on 2026-12-11: everything is committed locally (no remote). GitHub is not logged in on this PC, so nothing
was pushed and no repository was created. These steps are for the owner.

## Already done (verified locally)
- [x] gitleaks over the full history and the files at HEAD: no leaks (`make secrets-scan`, after every commit).
  `scripts/publish-github.sh` scans a `git archive HEAD` snapshot, not the folder: the folder also holds
  git-ignored state (`.state/*.tfstate`) with lab secrets that are never pushed, and a folder scan stopped on
  them (found 2026-12-11 before the first publish; fixed).
- [x] No secrets in the repository: generated passwords, unseal keys, kubeconfigs and certificates live in
  `~/.sentinelcloud/` (mode 0600); `.gitignore` blocks `*.env`, keys, certificates, kubeconfigs, tfstate.
- [x] CI workflow linted (actionlint), actions pinned to commit SHAs, the whole pipeline run locally (`make ci`).
- [x] Every OpenTofu stage passes `tofu fmt` and `tofu validate` (`make validate`).
- [x] `make gitops-repo URL=...` dry-run tested in a throwaway worktree (`tests/m10/gitops-repo-dry-run.txt`):
  rewrites the 8 repository URLs in `gitops/`, every file still parses. A first version was buggy and was fixed.

## Decision before the push: author e-mail
All 58+ commits use the placeholder `nasri@pexa.localdomain` (not a real address, so nothing personal leaks).
- **Keep history (recommended)**: `scripts/publish-github.sh`. Future commits use the GitHub noreply address.
  Old commits show the name but are not linked to the GitHub profile. Commit hashes quoted in the docs and
  evidence (e.g. the incident fix `41dbe60`, the rollback `451686c`) stay valid.
- **Rewrite**: `REWRITE=yes scripts/publish-github.sh`. All commits get the noreply address and link to the
  profile, but **every hash changes**: the hashes quoted in `docs/`, `incident-response/` and `tests/` would point
  to nothing on GitHub. A git bundle of the old history is written to `~/.sentinelcloud/backups/` first.

## Steps
1. In Ubuntu: `gh auth login` (GitHub.com, HTTPS, browser). Your credentials stay with gh; no script reads them.
2. `cd ~/src/sentinelcloud && scripts/publish-github.sh` (or with `REWRITE=yes`). It stops if a remote or a
   repository with that name exists, if the tree is dirty, or if gitleaks finds anything; then it creates the
   **public** repository `sentinelcloud` and pushes `main`.
3. GitHub settings: Actions -> General -> Workflow permissions: read (the workflow requests `packages: write` and
   `id-token: write` itself); enable Dependabot alerts; branch protection on `main` (require the CI checks).
4. Watch the first CI run: `gh run watch`. Expected: the same jobs as `make ci`, plus GHCR push, cosign keyless
   signing and the SBOM attestation (never tested yet: M6 "Not tested yet").
5. Verify the signature from the PC: the `cosign verify` command in [docs/cicd.md](cicd.md) (step 3 there).
6. Move Argo CD to GitHub ([docs/gitops.md](gitops.md), "Moving to GitHub"):
   `make gitops-repo URL=https://github.com/<login>/sentinelcloud.git`, commit, `git push`,
   `tofu -chdir=infrastructure/opentofu/70-gitops apply -var allow_github_egress=true`, `make gitops-bootstrap`,
   then `make test-m7` (the mirror checks will need updating once the mirror is retired).
7. Activate image-signature admission: turn `kubernetes/policies/stubs/verify-image-signatures.yaml` into a real
   policy for `ghcr.io/<login>/hr-api` (M6/M7 open item), test that an unsigned image is refused.
8. Record a demo video following [docs/demo-script.md](demo-script.md) and add screenshots
   ([screenshots/README.md](../screenshots/README.md)).
