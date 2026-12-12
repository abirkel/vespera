#!/usr/bin/bash
# Out-of-tree kernel modules. These must match the base kernel EXACTLY.
#
# The kernel is never replaced: kinoite-main ships Fedora's kernel rebuilt and
# signed with the ublue MOK, which is what lets prebuilt signed kmods load under
# Secure Boot. A kernel swap here would break that chain.
source "${CTX}/build_files/lib/common.sh"

KVER="$(kernel_version)"
log "Installing kmods for kernel ${KVER}"

# ---------------------------------------------------------------------------
# v4l2loopback — virtual video device, for any "use this app as a webcam" workflow.
# From ghcr.io/ublue-os/akmods (`main`, matching Fedora's kernel), bind-mounted by the
# Containerfile. Two halves: the userspace package and the kmod for this exact kernel.
#
# FATAL if missing. This is a required driver, not an optional extra.
#
# BASE_TAG is `latest`, so the base rolls to Fedora N+1 on its own, and the CI workflows
# pick the matching akmods release from the base's labels. A direct local build uses
# AKMODS_TAG as written: if the base is on F45 while AKMODS_TAG says main-44, no kmod
# can match. Fedora-release matching alone is
# also not enough: akmods and the base image can be on the same Fedora release but
# different kernel builds (e.g. base on 7.1.13-200.fc44 while akmods only has
# 7.2.4-200.fc44), in which case the kmod filename simply will not match KVER. Both
# cases must stop the build rather than silently ship without the virtual camera.
#
# CONSEQUENCE: akmods has no schedule tying it to kinoite-main's own kernel bumps,
# so a Renovate digest bump on akmods can land ahead of the base image picking up the
# matching kernel. If a build fails here right after an akmods digest bump, that is
# almost certainly why. Re-dispatch once the base image's next rebuild lands the same
# kernel, or pin AKMODS_TAG back to a digest whose kernel matches KVER, or set
# ENABLE_V4L2LOOPBACK=0 for a local build that deliberately does without it.
# ---------------------------------------------------------------------------
if [[ "${ENABLE_V4L2LOOPBACK:-1}" != "1" ]]; then
    info "v4l2loopback: disabled by ENABLE_V4L2LOOPBACK=0"
else
    base_fedora="$(fedora_version)"
    akmods_fedora="$(
        find "${AKMODS_RPMS}" -name '*.rpm' -printf '%f\n' 2>/dev/null \
            | grep -oE '\.fc[0-9]+\.' | grep -oE '[0-9]+' | sort -u | head -1
    )"
    if [[ -z "${akmods_fedora}" ]]; then
        die "could not determine the akmods image's Fedora version; cannot verify
  v4l2loopback compatibility. Check that ${AKMODS_RPMS} was mounted correctly."
    elif [[ "${akmods_fedora}" != "${base_fedora}" ]]; then
        die "AKMODS IMAGE IS OUT OF SYNC WITH THE BASE.
  base image  : Fedora ${base_fedora}
  akmods image: Fedora ${akmods_fedora}
  ACTION: edit the Containerfile and set
      ARG AKMODS_TAG=\"main-${base_fedora}\"
  v4l2loopback (virtual camera) is a required driver for this image. The build
  stops rather than shipping without it. ENABLE_V4L2LOOPBACK=0 skips this driver
  entirely for a deliberate local build without it."
    else
        info "akmods image matches the base: Fedora ${base_fedora}"
    fi

    v4l2_common=( "${AKMODS_RPMS}"/common/v4l2loopback-*.rpm )
    v4l2_kmod=( "${AKMODS_RPMS}/kmods/kmod-v4l2loopback-${KVER}-"*.rpm )

    if [[ -f "${v4l2_common[0]:-}" && -f "${v4l2_kmod[0]:-}" ]]; then
        dnf5 -y install "${v4l2_common[0]}" "${v4l2_kmod[0]}"
        info "v4l2loopback installed for ${KVER}"
    else
        printf '\n' >&2
        printf 'kmod-v4l2loopback builds present in the akmods image:\n' >&2
        for f in "${AKMODS_RPMS}/kmods/"*v4l2loopback*; do
            [[ -e "${f}" ]] && printf '  %s\n' "${f##*/}" >&2
        done
        printf '\n' >&2
        die "no kmod-v4l2loopback build for kernel ${KVER}; virtual camera would be
  missing. Looked for: ${AKMODS_RPMS}/kmods/kmod-v4l2loopback-${KVER}-*.rpm
  This usually means the pinned AKMODS_TAG in the Containerfile has moved to a
  newer kernel build than the current base image ships. Either wait for the base
  image's next kernel bump to catch up, or pin AKMODS_TAG back to a digest whose
  kernel matches ${KVER}. ENABLE_V4L2LOOPBACK=0 skips this driver entirely for a
  deliberate local build without it."
    fi

    # Load it on boot but keep it inert until something opens it.
    install -Dm0644 /dev/stdin /usr/lib/modules-load.d/v4l2loopback.conf <<'EOF'
v4l2loopback
EOF
    install -Dm0644 /dev/stdin /usr/lib/modprobe.d/v4l2loopback.conf <<'EOF'
# exclusive_caps=1 is required for Chromium/Firefox to see it as a capture device.
options v4l2loopback devices=1 exclusive_caps=1 card_label="Virtual Camera"
EOF
fi

# ---------------------------------------------------------------------------
# yeetmouse — raw mouse-input accel driver, from the COPR project abirkel/yeetmouse
# (built by github.com/abirkel/yeetmouse-rpm).
#
# FATAL if it cannot be installed. The kmod package name embeds the exact kernel version
# and Provides `kernel-modules-for-kernel = <exact kver>`, so it only resolves when COPR
# has a build for the kernel this base ships. Shipping an image where the mouse driver is
# silently absent is not acceptable, so the build stops instead.
#
# build.yml runs .github/scripts/ensure_yeetmouse_kmod.py before this build. When COPR
# lacks the kmod for the base kernel it triggers yeetmouse-rpm's poll-kernel-bump
# workflow and waits for the package, so reaching this failure in CI means that preflight
# already gave up or was skipped. Locally, run that workflow by hand, or set
# ENABLE_YEETMOUSE=0 for a build that deliberately does without it.
#
# The module is not signed for Secure Boot. The old abirkel-stable builds were not
# either, so this is unchanged from before the COPR move.
# ---------------------------------------------------------------------------
if [[ "${ENABLE_YEETMOUSE:-1}" != "1" ]]; then
    info "yeetmouse: disabled by ENABLE_YEETMOUSE=0"
else
    yeetmouse_repo='copr:copr.fedorainfracloud.org:abirkel:yeetmouse'
    copr_repo="https://copr.fedorainfracloud.org/coprs/abirkel/yeetmouse/repo"
    copr_repo+="/fedora-$(fedora_version)/abirkel-yeetmouse-fedora-$(fedora_version).repo"
    log "yeetmouse (COPR abirkel/yeetmouse)"
    dnf5 -y config-manager addrepo --overwrite --from-repofile="${copr_repo}"

    # --enable-repo adds this repo to the ones already enabled, so Fedora still
    # provides the dependencies (glibc, systemd, ...).
    # yeetmouse-gui has been its own package since yeetmouse-rpm 332474a; before that
    # the yeetmouse package shipped /usr/bin/yeetmouse-gui. Keep this list in step with
    # the packages .github/scripts/ensure_yeetmouse_kmod.py checks (a unit test reads
    # this exact line, so keep it on one line).
    yeetmouse_pkgs=("kmod-yeetmouse-${KVER}" yeetmouse yeetmouse-gui)
    if dnf5 -y install --enable-repo="${yeetmouse_repo}" "${yeetmouse_pkgs[@]}"; then
        info "yeetmouse installed for ${KVER}"
    else
        # Print the diagnostic BEFORE dying, so the log says which builds are available
        # rather than just that this set is not installable.
        printf '\n' >&2
        printf 'yeetmouse builds present in COPR abirkel/yeetmouse:\n' >&2
        dnf5 repoquery --disablerepo='*' --enablerepo="${yeetmouse_repo}" \
            --qf '    %{name} %{evr}.%{arch}\n' 'kmod-yeetmouse*' 'yeetmouse*' \
            2>/dev/null | grep -v '\.src$' | sort -u >&2 || true
        printf '\n' >&2
        die "no installable yeetmouse package set for ${KVER} in COPR abirkel/yeetmouse.
  Run poll-kernel-bump.yml in abirkel/yeetmouse-rpm, then re-run this build.
  ENABLE_YEETMOUSE=0 skips yeetmouse entirely."
    fi

    # The GUI's Requires: yeetmouse is unversioned, so check the pair came from the
    # same upstream pin, and that the binary is still where users run it from. The
    # queries are guarded so a failure reaches die instead of tripping set -e.
    ym_ver="$(rpm -q --qf '%{EPOCHNUM}:%{VERSION}' yeetmouse)" \
        || die "rpm cannot query the just-installed yeetmouse package"
    gui_ver="$(rpm -q --qf '%{EPOCHNUM}:%{VERSION}' yeetmouse-gui)" \
        || die "rpm cannot query the just-installed yeetmouse-gui package"
    [[ "${ym_ver}" == "${gui_ver}" ]] \
        || die "yeetmouse ${ym_ver} and yeetmouse-gui ${gui_ver} are from different pins"
    [[ -x /usr/bin/yeetmouse-gui ]] \
        || die "yeetmouse-gui is installed but /usr/bin/yeetmouse-gui is missing"

    dnf5 -y config-manager setopt "${yeetmouse_repo}".enabled=0
fi

# ---------------------------------------------------------------------------
# nct6687d — fan control for NCT6686D / NCT6687D-R Super-I/O chips (many ASRock, MSI and
# ASUS boards). coolercontrold modprobes it for those chips; the in-tree nct6683 driver is
# read-only. akmods' `main` flavor does not build it and Terra only ships an akmod (which
# needs akmods and rpm-build), so it is built here from a pinned upstream commit. Bump
# NCT6687D_COMMIT by hand to take a newer driver.
#
# FATAL like the kmods above: a failed build must not publish an image that silently lost
# fan control. ENABLE_NCT6687D=0 skips it. The module is unsigned, so Secure Boot rejects it.
# ---------------------------------------------------------------------------
NCT6687D_COMMIT="3e4861052c5d7931e66b6cb6a6484e733ff8a419"

if [[ "${ENABLE_NCT6687D:-1}" != "1" ]]; then
    info "nct6687d: disabled by ENABLE_NCT6687D=0"
else
    # Packages the build adds are removed again; gcc and make are already in the image.
    # libzstd-devel also upgrades libzstd to the repo version, which stays.
    pkgs_before="$(rpm -qa --qf '%{NAME}\n' | sort -u)"
    retry 3 15 dnf5 -y install "kernel-devel-${KVER}" gcc make elfutils-libelf-devel

    kdir="/usr/src/kernels/${KVER}"
    src="$(mktemp -d)"
    git -C "${src}" init -q
    retry 3 15 git -C "${src}" fetch -q --depth 1 \
        https://github.com/Fred78290/nct6687d.git "${NCT6687D_COMMIT}"
    git -C "${src}" checkout -q FETCH_HEAD

    make -C "${kdir}" "M=${src}" modules
    # CONFIG_MODULE_SIG_ALL= because kernel-devel has no signing key to sign with.
    make -C "${kdir}" "M=${src}" INSTALL_MOD_DIR=extra/nct6687d INSTALL_MOD_STRIP=1 \
        CONFIG_MODULE_SIG_ALL= modules_install
    rm -rf "${src}"

    [[ "$(modinfo -k "${KVER}" -F vermagic nct6687 2>/dev/null)" == "${KVER} "* ]] \
        || die "nct6687d was built but modinfo does not find it for ${KVER}"
    info "nct6687d installed for ${KVER}"

    pkgs_after="$(rpm -qa --qf '%{NAME}\n' | sort -u)"
    pkgs_added="$(comm -13 <(printf '%s\n' "${pkgs_before}") <(printf '%s\n' "${pkgs_after}"))"
    # shellcheck disable=SC2086  # one package name per word
    [[ -z "${pkgs_added}" ]] || dnf5 -y remove --no-autoremove ${pkgs_added}
fi
