# Keycloak "optimized" image: build-time options are baked in once (kc.sh build), so the container
# starts faster and never writes to its own filesystem (it runs with readOnlyRootFilesystem).
# Base: the official image, pinned by digest. No Bitnami.
ARG KC_BASE=quay.io/keycloak/keycloak:26.8.2@sha256:b12c63c23040beff917078db3d32acfefae21383dc96362cd4b47dd7a9e3ec43

FROM ${KC_BASE} AS builder
ENV KC_DB=postgres \
    KC_HEALTH_ENABLED=true \
    KC_METRICS_ENABLED=true \
    KC_CACHE=local
RUN /opt/keycloak/bin/kc.sh build

FROM ${KC_BASE}
COPY --from=builder /opt/keycloak/ /opt/keycloak/
USER 1000
ENTRYPOINT ["/opt/keycloak/bin/kc.sh"]
CMD ["start", "--optimized"]
