# Fedora Kinoite base, always given as an exact digest:
#   quay.io/fedora/fedora-kinoite@sha256:<64 hex characters>
# There is deliberately no default. A default tag such as ":45" would let a
# plain `podman build` silently use whatever image the tag points at today.
# `just build` fills this in from build_files/resolve-kinoite-base.sh, the
# same script CI uses, and rejects anything that is not a digest.
ARG KINOITE_BASE

# Allow build scripts to be referenced without being copied into the final image
FROM scratch AS ctx
COPY build_files /
COPY system_files /system_files
# Public Cosign key(s) that release images are signed with. Normally just
# cosign.pub; a second cosign-*.pub is added only during a key rotation
# (docs/image-signatures.md). Installed by install-signature-policy.sh.
COPY cosign*.pub /signing-keys/

# Stage 1: NVIDIA build environment. Never shipped; see Stage 2.
FROM ${KINOITE_BASE} AS nvidia-prep

# Install the NVIDIA build dependencies. No signing key is mounted here.
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    bash /ctx/nvidia-prep.sh

# Compile and sign the module. This is the only step that sees the private
# key, and this stage is never shipped: the runtime below starts again from
# a fresh Kinoite base and receives only the signed RPM and the certificate.
FROM nvidia-prep AS nvidia-builder
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=secret,id=module_signing_key \
    --mount=type=secret,id=module_signing_cert \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    bash /ctx/nvidia-build.sh

# Stage 2: the published image. Built from a fresh Kinoite base so it cannot
# rely on, or ship, anything from the NVIDIA builder's toolchain.
FROM ${KINOITE_BASE} AS runtime

# Use the signed RPM exported by the NVIDIA builder through an ephemeral
# build-stage mount instead of COPY. DNF can install it, but the original RPM
# archive never enters a runtime image layer (or the final OCI image).
# Its kernel-uname-r requirement must match this clean Kinoite base.
# RPM Fusion is enabled by enable-rpmfusion.sh, which verifies the release
# packages against pinned key fingerprints before installing them.
RUN --mount=type=bind,from=nvidia-builder,source=/usr/share/atomic-hat/build-artifacts/nvidia,target=/run/atomic-hat-nvidia-rpms,ro \
    --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /ctx/enable-rpmfusion.sh && \
    dnf5 install -y --exclude='kernel*' --setopt=install_weak_deps=False \
      /run/atomic-hat-nvidia-rpms/kmod-nvidia-*.rpm \
      xorg-x11-drv-nvidia \
      xorg-x11-drv-nvidia-cuda \
      xorg-x11-drv-nvidia-power

# Carry only the exact public certificate from the NVIDIA builder into
# the clean runtime. nvidia-build.sh used this certificate to verify every module
# signature, so it is the one to enroll in MOK.
# Keep it under image-managed /usr so it survives bootc deployment updates.
# No NVIDIA signing private key is copied into the runtime.
COPY --from=nvidia-builder /etc/pki/akmods/certs/public_key.der /usr/share/atomic-hat/certs/nvidia-module-signing.der

# Install the full Atomic Hat desktop application set into the clean runtime.
# Fedora links /opt to /var/opt (user data that bootc never updates). Make it
# a real, image-managed directory so third-party RPMs such as 1Password can
# install into it and be replaced on every upgrade.
RUN if [ -L /opt ]; then rm /opt; fi && mkdir -p /opt
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    bash /ctx/runtime-apps.sh

# Require a valid Cosign signature for this image's own repository, so
# `bootc upgrade` refuses an unsigned or wrongly signed update.
# Explained in docs/image-signatures.md; checked again by validate-final.sh.
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    bash /ctx/install-signature-policy.sh image /ctx/signing-keys/cosign.pub \
      $(find /ctx/signing-keys -name 'cosign-*.pub' | sort)

# Name the boot menu entry "Atomic Hat 45 (<build date>, build <n>)" instead
# of Fedora's "Fedora Linux 45.<Fedora compose> (Kinoite)". Changes only
# PRETTY_NAME in /usr/lib/os-release; explained in set-boot-name.sh.
# Declared this late on purpose: the date changes every build, so every
# step after these ARGs reruns, while the steps above stay cached.
ARG BOOT_NAME_DATE
ARG BOOT_NAME_BUILD
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    bash /ctx/set-boot-name.sh "${BOOT_NAME_DATE}" "${BOOT_NAME_BUILD}"

# Clean the actual runtime filesystem after the /var/log cache mount is gone.
# Removing /var/log/dnf5.log inside runtime-apps.sh only affects its cache
# mount, not a log created in the earlier NVIDIA RPM installation layer.
# DNF's per-repository countme files are ephemeral and rebuilt as needed.
# /run/setrans is a runtime-only directory; fail rather than discard content
# if a package unexpectedly populated it.
RUN set -eu; \
    rm -f -- /var/log/dnf5.log; \
    rm -rf -- /var/lib/dnf/repos; \
    if [ -d /run/setrans ]; then rmdir /run/setrans; fi; \
    test ! -e /var/log/dnf5.log; \
    test ! -e /var/lib/dnf/repos; \
    test ! -e /run/setrans

# Validate the complete runtime after all package transactions and cleanup.
# Run the shared validator for local and CI builds without shipping the script.
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    bash /ctx/validate-final.sh
RUN bootc container lint

# The distributable image is the clean runtime, not the NVIDIA builder.
# Pull request workflows validate it without publishing to GHCR.
FROM runtime AS final
