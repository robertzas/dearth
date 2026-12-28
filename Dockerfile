# Dearth Hub image (SPEC §14.6): the Dart Hub + the Flutter web app it serves.
#
#   tool/build_all.sh --hub-image        # builds dist/web, then this image
#   docker build -t dearth-hub .         # uses whatever is in dist/web (may be empty → API only)
# Partial reproducibility (OPS-6): the base images are digest-pinned, the
# Pub lockfile is enforced, and libvips comes from the pinned Debian source
# version below. apt-get itself still talks to live Debian repositories, so
# build/tool and runtime library versions are not bit-for-bit fixed; a builder
# should update DEBIAN_DIGEST and VIPS_VERSION deliberately together.
ARG DART_VERSION=3.14.3
# Docker's official images, pulled from Google's mirror of them: CI runners
# share addresses, and anonymous pull limits failed builds with 429s on
# Docker Hub (2026-10-09) and then on AWS's copy (public.ecr.aws, every
# amd64 try on 2026-10-14).
ARG REGISTRY=mirror.gcr.io/library
# Multi-arch index digests (OPS-6): update deliberately with the version/tag.
ARG DART_DIGEST=sha256:31b42c0bb0560957418577584c6f4d58f18dd418732a44e44e37b87799e67222
ARG DEBIAN_DIGEST=sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
# libvips is built from Debian trixie's source package. The base image digest
# and this source version are pinned together, but Debian's apt repositories
# are live (not snapshot-pinned) so apt dependency versions can still move;
# when trixie replaces this source version, update VIPS_VERSION and
# DEBIAN_DIGEST together. See docs/development.md ("Releases and updates").
ARG VIPS_VERSION=8.16.1-1+deb13u2

# ── 1. Hub build (pure Dart workspace subset; no Flutter SDK needed) ─────────
FROM ${REGISTRY}/dart:${DART_VERSION}@${DART_DIGEST} AS hub-build
RUN apt-get update && apt-get install -y --no-install-recommends build-essential && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY analysis_options.yaml ./
COPY packages/dearth_core packages/dearth_core
COPY packages/dearth_integrations packages/dearth_integrations
COPY hub/dearth_hub hub/dearth_hub
# The workspace subset the Hub needs (CI's Hub jobs use the same files). The
# lockfile lives outside the workspace member's parent so the root
# `flutter pub get` never deletes it.
COPY hub/pubspec.workspace.yaml pubspec.yaml
COPY tool/hub-build/pubspec.lock pubspec.lock
# The locked resolution is part of the image: an unreviewed dependency bump
# can never reach the always-on Hub (OPS-6).
RUN dart pub get --enforce-lockfile \
 && cd hub/dearth_hub && dart build cli -o /out

# ── 2. libvips, for the pictures a family has (SPEC §14.4) ────────────────────
# Debian's own source, with its security patches, built for JPEG, PNG, WebP,
# HEIC, AVIF and GIF. Its package also reads PDF, SVG, slides, HDF5 and
# whatever ImageMagick does, and brings 130 MB of libraries for them.
FROM ${REGISTRY}/debian:trixie-slim@${DEBIAN_DIGEST} AS vips-build
ARG VIPS_VERSION
RUN sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/debian.sources \
 && apt-get update \
 && apt-get install -y --no-install-recommends build-essential dpkg-dev meson pkgconf \
      libexif-dev libexpat1-dev libglib2.0-dev libheif-dev libhwy-dev libjpeg62-turbo-dev liblcms2-dev libpng-dev libwebp-dev
WORKDIR /src
RUN apt-get source "vips=$VIPS_VERSION" \
 && cd vips-*/ \
 && sed -i "/^subdir('\(man\|po\|test\|fuzz\)')/d" meson.build \
 && meson setup build --prefix=/usr/local --libdir=lib --buildtype=release --strip \
      -Dauto_features=disabled -Dmodules=disabled -Dcplusplus=false -Dexamples=false -Dintrospection=disabled \
      -Dexif=enabled -Dheif=enabled -Dhighway=enabled -Djpeg=enabled -Dlcms=enabled -Dpng=enabled -Dwebp=enabled \
 && DESTDIR=/built meson install -C build --tags runtime \
 && mkdir -p /out/bin /out/lib /out/share/doc/libvips \
 && cp /built/usr/local/bin/vips /built/usr/local/bin/vipsheader /out/bin/ \
 && cp -P /built/usr/local/lib/libvips.so.* /out/lib/ \
 && cp debian/copyright /out/share/doc/libvips/

# ── 3. Runtime ────────────────────────────────────────────────────────────────
FROM ${REGISTRY}/debian:trixie-slim@${DEBIAN_DIGEST}
ARG VERSION=dev
LABEL org.opencontainers.image.title="Dearth Hub" \
      org.opencontainers.image.description="Family command center hub: sync, integrations, photos, web app" \
      org.opencontainers.image.source="https://github.com/robertzas/dearth" \
      org.opencontainers.image.licenses="AGPL-3.0-only" \
      org.opencontainers.image.version="${VERSION}"
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates tzdata \
      libexif12 libexpat1 libglib2.0-0t64 libheif1 libheif-plugin-dav1d libheif-plugin-libde265 libhwy1t64 \
      libjpeg62-turbo liblcms2-2 libpng16-16t64 libwebp7 libwebpdemux2 libwebpmux3 \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home-dir /data --shell /usr/sbin/nologin dearth \
 && mkdir -p /data && chown dearth:dearth /data
COPY --from=vips-build /out/ /usr/local/
# A format libvips can't read any more would only show as pictures served at
# full size, or not at all: no image is built without this passing.
RUN --mount=type=bind,source=tool/image_formats.sh,target=/image_formats.sh ldconfig && sh /image_formats.sh
COPY --from=hub-build /out/bundle /app
# dist/ always exists (dist/.keep); dist/web, the Flutter web build, lands in
# /app/web when present (.dockerignore keeps the rest of dist/ out). Without
# it the Hub serves the API only.
COPY dist/ /app/
# The release version (CI passes a semantic version): the Hub reports it
# and compares it with GitHub's latest release (SPEC §15.3).
ENV DEARTH_VERSION=${VERSION} \
    DEARTH_DATA_DIR=/data \
    DEARTH_WEB_DIR=/app/web \
    DEARTH_PORT=8080
USER dearth
EXPOSE 8080
VOLUME ["/data"]
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 CMD ["/app/bin/dearth_hub", "healthcheck"]
ENTRYPOINT ["/app/bin/dearth_hub"]
CMD ["serve"]
