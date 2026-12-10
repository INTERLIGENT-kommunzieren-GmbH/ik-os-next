# Build context: scripts and assets, bind-mounted so they never land in the image.
FROM scratch AS ctx
COPY build_files /
COPY backgrounds /backgrounds
COPY teams-backgrounds /teams-backgrounds
COPY flatpaks /flatpaks
COPY logos /logos
COPY system_files /system_files

# Dakota has no package manager (no dnf, rpm, cpio or ImageMagick). Third-party
# apps are fetched, verified and unpacked here, and the Teams backgrounds are
# rendered here; the image stage only installs the result.
FROM quay.io/fedora/fedora:latest AS assets
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/fetch-apps.sh

# Base image: Bluefin Dakota (GNOME OS, built from source with BuildStream).
FROM ghcr.io/projectbluefin/dakota:stable

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=bind,from=assets,source=/out,target=/assets \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build.sh

RUN bootc container lint
