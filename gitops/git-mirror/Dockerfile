# In-cluster read-only Git mirror (M7). Alpine + git + git-daemon only; built into the local registry
# and scanned with the same Trivy gate as the HR image (`make git-mirror-image`).
# The public alpine/git image was the first choice, but it ships without `git daemon`.
FROM docker.io/library/alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

# apk upgrade: the first build was BLOCKED by our own Trivy gate (7 fixable HIGH in the base layer, e.g.
# busybox). Upgrading at build time picks up Alpine's security fixes; Dependabot moves the base digest.
RUN apk upgrade --no-cache \
 && apk add --no-cache git=2.49.1-r0 git-daemon=2.49.1-r0 \
 && addgroup -g 65532 -S git && adduser -u 65532 -S -G git -h /tmp -s /sbin/nologin git

USER 65532:65532
EXPOSE 9418
ENTRYPOINT ["git"]
CMD ["--version"]
