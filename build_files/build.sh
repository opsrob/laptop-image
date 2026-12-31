#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
# (includes the yum.repos.d/*.repo files for vscode/1password/hashicorp/google-chrome)
cp -avf "/ctx/system_files"/. /

# Unauthenticated api.github.com calls share the runner's IP-wide rate limit
# (60/hr) and intermittently 403 the nightly build. Use the token mounted as
# a build secret (see Containerfile / ci/build-image.sh) when there is one.
#
# Every `curl --retry 3` in this script also passes --retry-all-errors: plain
# --retry only covers timeouts and HTTP 408/429/5xx, so a connection reset
# (curl exit 56, seen downloading the Proton Mail rpm) failed the whole build.
gh_latest_release() {
    local auth=()
    if [[ -s /run/secrets/gh_token ]]; then
        auth=(-H "Authorization: Bearer $(cat /run/secrets/gh_token)")
    fi
    curl -fsSL --retry 3 --retry-all-errors "${auth[@]}" "https://api.github.com/repos/$1/releases/latest"
}

# Compile the dconf defaults dropped into /etc/dconf/db/local.d/ (power
# defaults below) into /etc/dconf/db/local - both the source .d file and
# this compiled db live under /etc, so (unlike /var) they're part of the
# ostree/bootc image commit and don't need a first-boot step.
dconf update

### Repo/key setup not covered by a plain .repo file in system_files/

FEDORA_VERSION=$(rpm -E %fedora)

# RPM Fusion for full codecs and hardware video. Stock Silverblue ships the
# patent-stripped ffmpeg-free and Fedora's libva-intel-media-driver, which is
# built without Intel's non-free kernels (that's most of the iHD encode
# side). Bluefin used to cover this with negativo17. Swap both to the
# RPM Fusion builds: this laptop is a Framework 12th Gen Intel (Alder Lake,
# Iris Xe), whose VAAPI driver is iHD - the legacy i965
# libva-intel-driver only targets Gen4-Gen7 and is deliberately not
# installed.
dnf5 install -y \
    "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${FEDORA_VERSION}.noarch.rpm" \
    "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${FEDORA_VERSION}.noarch.rpm"
dnf5 swap -y ffmpeg-free ffmpeg --allowerasing
dnf5 swap -y libva-intel-media-driver intel-media-driver --allowerasing
dnf5 install -y \
    gstreamer1-plugins-bad-freeworld \
    gstreamer1-plugins-ugly \
    gstreamer1-plugin-libav \
    libva-utils

# ProtonVPN publishes its repo config via a release RPM rather than a plain
# .repo file; --nogpgcheck matches the original Ansible task, which also
# disabled gpg check for this install.
dnf5 install -y --nogpgcheck \
    "https://repo.protonvpn.com/fedora-${FEDORA_VERSION}-stable/protonvpn-stable-release/protonvpn-stable-release-1.0.5-1.noarch.rpm"

# Proton Mail Bridge is installed from a one-off release asset (not a
# persistent repo), so its signing key needs importing explicitly first.
rpm --import https://proton.me/download/bridge/bridge_pubkey.gpg

### Install packages

# --skip-unavailable: some of these are already in the base image (or get
# pulled in transitively via @development-tools), and dnf5 hard-fails the
# *entire* transaction if any requested package is already installed -
# skip-unavailable makes it tolerate that instead of aborting everything.
#
# lm_sensors/powertop/smartmontools: laptop hardware diagnostics (temps and
# fans, power draw, NVMe health) that Bluefin shipped and stock Silverblue
# doesn't.
#
# fuse-libs: libfuse.so.2. Silverblue only ships fuse3, but AppImages built
# with the older dynamically linked runtime (StintBox among them) dlopen()
# libfuse2 to mount themselves and fail without it.
# fuse: provides /usr/bin/fusermount, the setuid helper libfuse2 execs to do
# the actual mount. fuse3 only ships fusermount3, so without this AppImages
# die with "fuse: failed to exec fusermount".
#
# tesseract + tesseract-langpack-eng: OCR for the photo-scan pipeline
# (~/code/picture_management), which reads printed date stamps locally
# before sending only handwriting to a vision model. The English langpack
# is listed explicitly so OCR works without relying on a weak dependency.
# perl-Image-ExifTool: the same pipeline writes dates, captions and
# keywords into the scans with exiftool, for digiKam to read.
# tmux: keeps SSH sessions (Claude Code from the tablet over the VPN) alive
# through dropped connections, and splits one SSH connection into panes.
# isync: mbsync, for the half-hourly Proton Mail pull to ~/Mail/proton (see
# mbsync-proton.service below).
dnf5 install -y --skip-unavailable \
    fuse \
    fuse-libs \
    lm_sensors \
    powertop \
    smartmontools \
    thunderbird \
    pykickstart \
    '@development-tools' \
    python3-pip \
    python3-psutil \
    python3-reportlab \
    tesseract \
    tesseract-langpack-eng \
    perl-Image-ExifTool \
    code \
    gimp \
    1password \
    dnf-plugins-core \
    terraform \
    inxi \
    lshw \
    xrandr \
    arandr \
    goaccess \
    procinfo \
    lsscsi \
    hwinfo \
    hdparm \
    unetbootin \
    cronie \
    python3 \
    python3-devel \
    bookworm \
    pylint \
    perl \
    vlc \
    golang \
    qbittorrent \
    nodejs24 \
    nodejs24-npm \
    nm-connection-editor \
    abcde \
    lame \
    flac \
    python3-eyed3 \
    iftop \
    alien \
    7zip \
    audacity \
    easytag \
    gh \
    isync \
    gnome-boxes \
    hddtemp \
    inkscape \
    java-25-openjdk-headless \
    linkdupes \
    mediawriter \
    nmap \
    unoconv \
    google-chrome-stable \
    chezmoi \
    age \
    tmux \
    btop

# proton-vpn-gnome-desktop pulls in proton-vpn-daemon, whose %posttrans
# scriptlet tries to reach a live D-Bus system bus (only after already
# successfully creating its systemd unit symlink) - there's no bus in a
# container build, so it exits non-zero. RPM itself calls this
# "Non-critical" and keeps going, but dnf5 treats it as fatal to the
# *whole* transaction regardless (confirmed: build failed here after
# successfully installing 788/789 other packages). Install this one
# separately with scripts disabled, then redo the one thing its %post
# actually needed to accomplish (the unit enable, which had already
# succeeded before the scriptlet died) explicitly.
dnf5 install -y --skip-unavailable --setopt=tsflags=noscripts \
    proton-vpn-gnome-desktop
systemctl enable me.proton.vpn.split_tunneling.service

# kernel-headers/dkms are deliberately NOT ported here yet - see the laptop
# bootc migration plan (~/.claude/plans/what-are-folk-using-zazzy-diffie.md,
# Step 2B): dkms needs out-of-tree kernel modules rebuilt against the exact
# deployed kernel, which is a different problem on an image-based system
# than on a regular mutable install (build the module into the image with
# akmods against the image's kernel if one is actually needed here, don't
# just dnf5 install dkms and hope).

# snapd is deliberately NOT installed. The old laptop's snap list
# (zotero-snap, signal-desktop, vivaldi, libation, hugo extended, obsidian,
# ghostty, plex-desktop) has been re-homed below: snap has no update
# integration on an image-based system and was only ever used here because
# these apps happened to be packaged that way on the old laptop.

# Ghostty isn't on Flathub and doesn't resolve from Fedora's own repos
# (confirmed via dnf5 search/repoquery on the Bluefin base) - it
# ships as source and relies on distro/community packaging. Using
# scottames/ghostty per
# https://copr.fedorainfracloud.org/coprs/scottames/ghostty/.
dnf5 copr enable -y scottames/ghostty

# Same repo_gpgcheck issue as OpenTofu/HashiCorp below: the GPG trust dnf5
# imports for a COPR during the build is tracked under /var and doesn't
# survive into the deployed ostree system, causing a re-import prompt on
# every fresh deployment. Package-level gpgcheck (untouched) still verifies
# each RPM's own signature, which is the check that actually matters.
sed -i 's/^repo_gpgcheck=.*/repo_gpgcheck=0/' /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:scottames:ghostty.repo

dnf5 install -y --skip-unavailable ghostty

# Libation (Audible library manager) ships an official Linux .rpm release
# asset rather than through any yum repo or Flathub - same pattern as
# Proton Bridge/zoom/ente below. Its %post scriptlet also hits the same
# failure class as proton-vpn-daemon below: it tries
# `sysctl fs.inotify.max_user_instances=524288`, which needs a live kernel
# to write to and fails with "permission denied" during a container build.
# RPM calls it non-critical and keeps going, but dnf5 aborts the whole
# transaction anyway - noscripts sidesteps it the same way.
LIBATION_URL=$(gh_latest_release rmcrackan/Libation \
    | grep -o '"browser_download_url": *"[^"]*linux-chardonnay-amd64\.rpm"' \
    | head -1 \
    | cut -d'"' -f4)
dnf5 install -y --nogpgcheck --setopt=tsflags=noscripts "${LIBATION_URL}"

# zotero, signal, vivaldi, obsidian, and plex-desktop all have official
# Flathub packages. `flatpak install --system` can't happen here though:
# it writes to /var/lib/flatpak, and /var isn't part of the ostree/bootc
# image commit (only /usr and /etc are) - a build-time install silently
# vanishes on deploy (VM/laptop-confirmed 2026-09-17). Using flatpak's own
# preinstall mechanism instead of a custom first-boot unit: dropping
# .preinstall files into /etc/flatpak/preinstall.d/ (see
# system_files/etc/flatpak/preinstall.d/), applied by
# flatpak-preinstall.service. It re-syncs on every boot (so adding/removing
# an app from this list later just works) and respects a user who's
# deliberately uninstalled one.
#
# Stock Silverblue ships neither the service nor a Flathub remote (Bluefin
# provided both), so system_files/ carries them: the unit (copied from
# Bluefin) and /etc/flatpak/remotes.d/flathub.flatpakrepo, unfiltered. The
# Fedora OCI flatpak remote that Silverblue adds on first boot is disabled
# so apps keep coming from Flathub only, as they did on Bluefin.
systemctl enable flatpak-preinstall.service
systemctl disable flatpak-add-fedora-repos.service

# Power defaults: performance mode, battery percentage shown, no
# auto-suspend when plugged in (other power settings left at their
# distro default). show-battery-percentage and sleep-inactive-ac-type are
# plain dconf keys, handled above via system_files/etc/dconf/db/local.d/ +
# `dconf update`. The Performance power profile can't be set that way
# though - it's set over the live system D-Bus (tuned-ppd), which doesn't
# exist during a container build (same class of problem as the flatpak
# installs above). No preinstall.d-style mechanism exists for power
# profiles, so this uses the same first-boot-unit pattern
# the flatpak installs originally used (see
# system_files/usr/lib/systemd/system/laptop-image-power-defaults.service
# and system_files/usr/libexec/).
systemctl enable laptop-image-power-defaults.service

# hugo (the old laptop's "extended" build) is a CLI tool, not a flatpak
# candidate, and upstream merged the extended/Sass features into the
# regular build years ago - installed via `brew install hugo` on first
# boot instead (see the dotfiles repo), nothing to do here.

# Proton Mail Bridge - install the latest release asset directly (same
# approach as the old Ansible task: look up the current release, install
# the matching x86_64 rpm).
PROTON_BRIDGE_URL=$(gh_latest_release ProtonMail/proton-bridge \
    | grep -o '"browser_download_url": *"[^"]*x86_64\.rpm"' \
    | head -1 \
    | cut -d'"' -f4)
dnf5 install -y "${PROTON_BRIDGE_URL}"

# Proton Mail desktop app - Proton publishes a bare RPM (no yum repo), plus
# a version.json with each release's URL and SHA512, which their support
# page tells you to check the download against. The RPM itself is unsigned
# (hence --nogpgcheck) and the checksum comes from the same proton.me origin
# as the file, so the SHA512 only catches a corrupted download - it is not
# an authenticity check like Bridge's imported signing key. Take the newest
# fully rolled-out "Stable" release rather than the unversioned
# ProtonMail-desktop-beta.rpm link, so the checksum is guaranteed to
# describe the file actually installed. No noscripts needed as of 1.14.0:
# the package has no scriptlets at all and installs entirely under /usr. If
# a later release adds a %post that needs a live system, add
# --setopt=tsflags=noscripts like Libation/Zoom above.
PROTON_MAIL_RELEASE=$(curl -fsSL --retry 3 --retry-all-errors https://proton.me/download/mail/linux/version.json \
    | python3 -I -c '
import json, sys
stable = [r for r in json.load(sys.stdin)["Releases"]
          if r["CategoryName"] == "Stable" and r["RolloutProportion"] == 1]
if not stable:
    sys.exit("Proton Mail: no fully rolled-out Stable release in version.json")
release = max(stable, key=lambda r: r["ReleaseDate"])
rpms = [f for f in release["File"] if "rpm" in f["Identifier"]]
if not rpms:
    sys.exit("Proton Mail: no rpm file in Stable release " + release["Version"])
print(rpms[0]["Url"], rpms[0]["Sha512CheckSum"])')
read -r PROTON_MAIL_URL PROTON_MAIL_SHA512 <<< "${PROTON_MAIL_RELEASE}"
curl -fsSL --retry 3 --retry-all-errors -o /tmp/ProtonMail-desktop.rpm "${PROTON_MAIL_URL}"
echo "${PROTON_MAIL_SHA512}  /tmp/ProtonMail-desktop.rpm" | sha512sum --check -
dnf5 install -y --nogpgcheck /tmp/ProtonMail-desktop.rpm
rm /tmp/ProtonMail-desktop.rpm

# Proton Drive CLI - a standalone Bun-compiled binary (no rpm, no repo),
# listed in its own version.json with a SHA512 per platform. Same caveat as
# the Mail app above: the checksum is served from the same origin as the
# binary, so it only catches a corrupted download. Installed to /usr/bin
# since /usr/local is a symlink into /var on an ostree system. Use the
# default linux/x64 build: Proton documents a linux/x64-baseline variant for
# CPUs without AVX2, but this laptop (12th Gen Intel) has AVX2.
PROTON_DRIVE_RELEASE=$(curl -fsSL --retry 3 --retry-all-errors https://proton.me/download/drive/cli/version.json \
    | python3 -I -c '
import json, sys
stable = [r for r in json.load(sys.stdin)["Releases"] if r["CategoryName"] == "Stable"]
if not stable:
    sys.exit("Proton Drive CLI: no Stable release in version.json")
release = max(stable, key=lambda r: r["ReleaseDate"])
files = [f for f in release["Files"] if f["Platform"] == "linux/x64"]
if not files:
    sys.exit("Proton Drive CLI: no linux/x64 file in Stable release " + release["Version"])
print(files[0]["Url"], files[0]["Sha512CheckSum"])')
read -r PROTON_DRIVE_URL PROTON_DRIVE_SHA512 <<< "${PROTON_DRIVE_RELEASE}"
curl -fsSL --retry 3 --retry-all-errors -o /tmp/proton-drive "${PROTON_DRIVE_URL}"
echo "${PROTON_DRIVE_SHA512}  /tmp/proton-drive" | sha512sum --check -
install -m 0755 /tmp/proton-drive /usr/bin/proton-drive
rm /tmp/proton-drive

# IDrive (command-line tools) is NOT installed here - it's installed manually
# after boot with IDrive's own `idriveforlinux.bin --install`, which
# hardcodes /opt/IDriveForLinux and writes its backend and state under it.
# That can't work in the read-only image /opt, so the image only provides an
# empty mountpoint that opt-IDriveForLinux.mount bind-mounts from the
# writable /var/opt/IDriveForLinux (see that unit for the install steps).
# The desktop app RPM was dropped: its %post needs dnf installs, /usr/share
# writes and more that don't fit an image-based system.
mkdir -p /opt/IDriveForLinux
systemctl enable opt-IDriveForLinux.mount

# Zoom and Ente Photos both ship as self-contained, unsigned release RPMs
# rather than through any yum repo - a bare `dnf5 install -y zoom`/`ente`
# doesn't resolve to anything (confirmed via `dnf5 repoquery` against every
# repo this image configures - both were only ever present on the old
# laptop from a one-off manual install `dnf install <downloaded-rpm>`,
# which the old Ansible task's `state: present` silently no-op'd on ever
# since instead of actually being able to reinstall from scratch).
#
# noscripts applied preemptively on both: other vendor desktop-app RPMs
# installed this way (proton-vpn-daemon, Libation) already hit the exact
# same failure class - a %post/%posttrans scriptlet assuming a
# live desktop/systemd environment (desktop database/icon cache updates,
# D-Bus calls) that doesn't exist in a container build, which RPM itself
# treats as non-critical but dnf5 treats as fatal to the whole
# transaction. If either actually needs a real postinstall step, this VM
# test (Step 4 of the migration plan) will surface it as a missing
# icon/mime association, not a build failure to debug blind.
dnf5 install -y --nogpgcheck --setopt=tsflags=noscripts \
    'https://zoom.us/client/latest/zoom_x86_64.rpm'

ENTE_URL=$(gh_latest_release ente/photos-desktop \
    | grep -o '"browser_download_url": *"[^"]*x86_64\.rpm"' \
    | head -1 \
    | cut -d'"' -f4)
dnf5 install -y --nogpgcheck --setopt=tsflags=noscripts "${ENTE_URL}"

### VueScan - scanner software (drives the Epson FastFoto FF-680W, which
### has no other Linux route to Epson's FastFoto features). Hamrick
### publishes no repo, signature or checksum, so there is nothing to verify
### the download against beyond TLS; the RPM is unsigned (--nogpgcheck).
### The file name encodes the version (vuex6498.rpm is 9.8.60) and the
### current one sits under files/ while older ones move to oldfiles/, so
### take the files/ link from the alternate-versions page rather than
### pinning a name (matched with its href=" so oldfiles/ links can't hit).
### Its %post only refreshes the icon and desktop caches and ignores
### failures (`||:`), so no noscripts is needed. The RPM's
### 60-vuescan.rules sets MODE="0666" on every scanner VueScan knows
### (~3600 USB IDs); it's removed in favour of a uaccess rule for just the
### FF-680W (system_files/usr/lib/udev/rules.d/70-epson-ff680w.rules).
### VueScan's in-app updater can't write to /usr; new versions arrive with
### the daily image build.
VUESCAN_RPM=$(curl -fsSL --retry 3 --retry-all-errors https://www.hamrick.com/alternate-versions.html \
    | grep -oE 'href="files/vuex64[0-9]+\.rpm"' \
    | head -1 \
    | cut -d'"' -f2)
if [[ -z "${VUESCAN_RPM}" ]]; then
    echo "VueScan: no files/vuex64*.rpm link on hamrick.com/alternate-versions.html" >&2
    exit 1
fi
curl -fsSL --retry 3 --retry-all-errors -o /tmp/vuescan.rpm "https://www.hamrick.com/${VUESCAN_RPM}"
dnf5 install -y --nogpgcheck /tmp/vuescan.rpm
rm /tmp/vuescan.rpm /usr/lib/udev/rules.d/60-vuescan.rules

### OpenCode - AI coding agent, both the terminal UI (`opencode`) and the
### Electron desktop app, at whatever version upstream's update API
### reports as latest (opencode.ai/update/api/latest/{cli,desktop}/opencode,
### the channel the docs' download links go through). gh_latest_release
### can't be used here: GitHub's /releases/latest marker has stayed on the
### 1.x line (verified 2026-11-25: it returns v1.19.6 with v2.4.2 already
### published), and the repo also publishes non-product releases
### (process-daemon-*, pr-*) that list endpoints would return. The update
### API tracks upstream's current major line, so a future 3.x will be
### picked up here without a change. Each manifest lists a sha256 per
### file, checked below; like the Proton checksums it comes from the same
### origin as the files, so it only catches a corrupted download.
opencode_file() {
    # $1 = manifest name (cli|desktop), $2 = asset; prints url sha256 version
    curl -fsSL --retry 3 --retry-all-errors "https://opencode.ai/update/api/latest/$1/opencode" \
        | python3 -I -c '
import json, sys
manifest = json.load(sys.stdin)
entry = manifest["metadata"]["files"].get(sys.argv[1])
if not entry or not entry.get("sha256") or not entry.get("url"):
    sys.exit("OpenCode: no " + sys.argv[1] + " with a url and sha256 in the latest " + manifest.get("version", "?") + " manifest")
print(entry["url"], entry["sha256"], manifest["version"])' "$2"
}

# The CLI and desktop are two separate manifests; require them to agree so
# both installs always come from the same release (the old single-release
# GitHub lookup got that for free). Upstream flipping only one of them
# fails the build loudly instead of shipping a mismatched pair.
OPENCODE_DESKTOP=$(opencode_file desktop opencode-desktop-linux-x86_64.rpm)
read -r OPENCODE_DESKTOP_URL OPENCODE_DESKTOP_SHA256 OPENCODE_DESKTOP_VERSION <<< "${OPENCODE_DESKTOP}"
OPENCODE_CLI=$(opencode_file cli opencode-linux-x64.tar.gz)
read -r OPENCODE_CLI_URL OPENCODE_CLI_SHA256 OPENCODE_CLI_VERSION <<< "${OPENCODE_CLI}"
if [[ "${OPENCODE_DESKTOP_VERSION}" != "${OPENCODE_CLI_VERSION}" ]]; then
    echo "OpenCode: desktop manifest is ${OPENCODE_DESKTOP_VERSION} but cli manifest is ${OPENCODE_CLI_VERSION}" >&2
    exit 1
fi

# Desktop app: an unsigned rpm that installs to /opt/OpenCode (fine here,
# since the Containerfile makes /opt part of the image). Its %post does
# update-alternatives for /usr/bin/ai.opencode, a user-namespace probe
# (unshare) to pick the chrome-sandbox mode, desktop/mime cache updates
# and an AppArmor profile install. The probe and alternatives state
# (/var/lib/alternatives) don't fit a container build, so it gets
# noscripts like Libation/Zoom. chrome-sandbox already ships as 0755,
# which is the right mode on Fedora (user namespaces on), and the
# .desktop entries call /opt/OpenCode directly, so the only %post step
# redone here is the /usr/bin symlink - 2.x renamed the launcher from
# ai.opencode.desktop to ai.opencode, so the 1.x symlink target is gone.
# The app's built-in updater can't install over an image-based /usr or
# /opt; new releases arrive with the nightly image build instead. The
# desktop bundles its own CLI copy (resources/opencode-cli, version-
# matched by the guard above), so it doesn't depend on /usr/bin/opencode.
#
# The 2.x rpm also no longer ships /usr/lib/.build-id/ symlinks (21
# entries in v1.19.6, 0 in v2.4.2), so the %_netsharedpath workaround the
# 1.x rpm needed against Ente's identical Electron chrome-sandbox is gone.
curl -fsSL --retry 3 --retry-all-errors -o /tmp/opencode-desktop.rpm "${OPENCODE_DESKTOP_URL}"
echo "${OPENCODE_DESKTOP_SHA256}  /tmp/opencode-desktop.rpm" | sha256sum --check -
dnf5 install -y --nogpgcheck --setopt=tsflags=noscripts /tmp/opencode-desktop.rpm
ln -sf /opt/OpenCode/ai.opencode /usr/bin/ai.opencode
rm /tmp/opencode-desktop.rpm

# Terminal UI: a single Bun-compiled binary in a tarball, installed to
# /usr/bin like proton-drive. The default x64 build needs AVX2, which this
# laptop (12th Gen Intel) has. The CLI's self-update is turned off with
# OPENCODE_DISABLE_AUTOUPDATE (system_files/usr/lib/environment.d/), so
# the image controls which version is installed; 2.x still honors the
# variable (checked against the v2.4.2 binary). The 2.x CLI embeds the
# opencode-pty daemon and self-extracts it, checksum-verified, into
# $XDG_STATE_HOME/opencode/pty on first use, so no extra component needs
# installing here.
curl -fsSL --retry 3 --retry-all-errors -o /tmp/opencode-linux-x64.tar.gz "${OPENCODE_CLI_URL}"
echo "${OPENCODE_CLI_SHA256}  /tmp/opencode-linux-x64.tar.gz" | sha256sum --check -
tar -xzf /tmp/opencode-linux-x64.tar.gz -C /tmp opencode
install -m 0755 /tmp/opencode /usr/bin/opencode
rm /tmp/opencode /tmp/opencode-linux-x64.tar.gz

# Plezy (Plex client for video and music): not on Flathub, so install the
# GitHub release RPM. The RPM is unsigned and from a single maintainer, so the
# version and sha256 are pinned here: a release published or replaced upstream
# can't reach the image until both are bumped on purpose. noscripts keeps its
# scriptlets from running as root; what its %post did (make crashpad_handler
# executable, refresh two caches) is done explicitly below.
PLEZY_VERSION=2.26.0
PLEZY_SHA256=e47a397b8ea6fa704e113fda089d55597e71bf3bf1457f3d8f6f8944906162e9
curl -fsSL --retry 3 --retry-all-errors -o /tmp/plezy.rpm \
    "https://github.com/edde746/plezy/releases/download/${PLEZY_VERSION}/plezy-linux-x64.rpm"
echo "${PLEZY_SHA256}  /tmp/plezy.rpm" | sha256sum --check -
dnf5 install -y --nogpgcheck --setopt=tsflags=noscripts /tmp/plezy.rpm
chmod +x /opt/plezy/lib/crashpad_handler
gtk-update-icon-cache -f -t /usr/share/icons/hicolor
update-desktop-database /usr/share/applications
rm /tmp/plezy.rpm

# python3-proton-keyring-linux (pulled in by proton-vpn-gnome-desktop) hard-
# requires gnome-keyring, but Fedora 45's Secret Service is oo7-daemon.
# With both installed, gnome-keyring's D-Bus activation file and autostart
# entries grab org.freedesktop.secrets before oo7-daemon starts; oo7-daemon
# then fails ("name already taken"), the PAM-unlocked oo7 login keyring goes
# unused, and gnome-keyring prompts "login keyring did not get unlocked" on
# every login. Proton VPN only talks to org.freedesktop.secrets over D-Bus
# (via python3-secretstorage), so oo7 serves it fine. Remove gnome-keyring
# alone, without its dependents, after the last dnf5 transaction so no later
# install sees the broken dependency and pulls it back in.
rpm -e --nodeps gnome-keyring

### pip / npm installs

# /usr/local isn't usable at build time on this image (almost certainly
# symlinked into /var for runtime mutability, which doesn't exist yet
# mid-build) - both tools default there and need pointing at /usr
# instead.
#
# pip: "OSError: No such file or directory: '/usr/local/lib'" without
# --prefix=/usr. --break-system-packages: Fedora's system pip otherwise
# refuses unmanaged installs (PEP 668).
pip install --break-system-packages --prefix=/usr 'dnspython>=1.16.0' virtualenv

# npm: "ENOTDIR: not a directory, mkdir '/usr/local'" without --prefix=/usr.
npm install -g --prefix=/usr aws-cdk

### tflint - the old Ansible task's install script
### (raw.githubusercontent.com/.../install_linux.sh) 404s now, upstream
### removed it; confirmed via `curl -fsSL` (which silently no-ops on a
### 404 rather than erroring the build - that's why the previous version
### of this line "succeeded" without actually installing anything).
### Download the release zip directly instead, same pattern as Proton
### Bridge/zoom/ente above.
TFLINT_URL=$(gh_latest_release terraform-linters/tflint \
    | grep -o '"browser_download_url": *"[^"]*tflint_linux_amd64\.zip"' \
    | cut -d'"' -f4)
curl -fsSL -o /tmp/tflint.zip "${TFLINT_URL}"
unzip -o /tmp/tflint.zip -d /usr/bin tflint
rm /tmp/tflint.zip

### goat - Bluesky's atproto CLI (account migration between PDSes, PLC
### rotation keys, repo/blob export, firehose debugging). Used for the
### @opsrob.com move to the self-hosted PDS (ansible-server, docs/
### upgrading-self-hosted-apps.md). Latest release, the same as tflint
### above, verified against the release's checksums file. Like the Proton
### checksums, it comes from the same origin as the tarball, so it only
### catches a corrupted download. The tarball is flat: goat plus its
### licence/readme files.
GOAT_TAG=$(gh_latest_release bluesky-social/goat \
    | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])')
GOAT_BASE="https://github.com/bluesky-social/goat/releases/download/${GOAT_TAG}"
curl -fsSL --retry 3 --retry-all-errors -o /tmp/goat_Linux_x86_64.tar.gz "${GOAT_BASE}/goat_Linux_x86_64.tar.gz"
curl -fsSL --retry 3 --retry-all-errors -o /tmp/goat_checksums.txt "${GOAT_BASE}/goat_${GOAT_TAG#v}_checksums.txt"
(cd /tmp && grep ' goat_Linux_x86_64\.tar\.gz$' goat_checksums.txt | sha256sum --check -)
tar -xzf /tmp/goat_Linux_x86_64.tar.gz -C /tmp goat
install -m 0755 /tmp/goat /usr/bin/goat
rm /tmp/goat /tmp/goat_Linux_x86_64.tar.gz /tmp/goat_checksums.txt

### aws-cli - the old Ansible task's `install.sh | bash -s -- --system`
### only supports two install modes: --system (hardcoded to
### /usr/local/aws-cli + /usr/local/bin, unusable at build time, same class
### of problem pip/npm hit above) or a user-local XDG install (also wrong -
### no real $HOME at build time). Neither works here. Use the zip-based
### installer directly instead, which accepts explicit --install-dir/
### --bin-dir, redirected to /usr like the pip/npm fixes above.
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install --install-dir /usr/aws-cli --bin-dir /usr/bin
rm -rf /tmp/awscliv2.zip /tmp/aws

### OpenTofu - installs via the official script's --install-method rpm,
### which drops a yum repo and dnf-installs the `tofu` package (goes
### through the normal package manager, so no /usr/local-style path
### problem like aws-cli above).
curl -fsSL https://get.opentofu.org/install-opentofu.sh \
    | sh -s -- --install-method rpm

### VM-verified 2026-09-15: the sslcacert bug the old Ansible task worked
### around does reproduce here - the repo file points at
### /etc/pki/tls/certs/ca-bundle.crt, which doesn't exist/work on Fedora,
### breaking dnf5 metadata refresh ("Problem with the SSL CA cert"). Both
### [opentofu] and [opentofu-source] sections need the same corrected
### value, so a plain sed (which touches every matching line) works fine
### here - unlike the old lineinfile task, which only rewrote the last
### match and needed ini_file to handle both sections independently.
sed -i 's#^sslcacert=.*#sslcacert=/etc/ssl/certs/ca-bundle.crt#' /etc/yum.repos.d/opentofu.repo

### opentofu.repo's two sections (opentofu, opentofu-source) both ship
### with repo_gpgcheck=1 and a remote gpgkey= URL. The install script
### above imports these keys during the build's own dnf5 transaction, but
### that trust is tracked under /var, which doesn't survive from the
### image build into a deployed ostree/bootc system - VM-tested
### 2026-09-16: rpm --import'ing both keys at build time (see git
### history) does NOT fix this, dnf5 still prompts to re-import on every
### fresh deployment. Package-level gpgcheck=1 (untouched) still verifies
### each RPM's own signature at install time, which is the check that
### actually matters; disabling the separate, weaker repo metadata check
### is what actually stops the prompt, same fix as HashiCorp's repo file.
sed -i 's/^repo_gpgcheck=.*/repo_gpgcheck=0/' /etc/yum.repos.d/opentofu.repo

### CloudFront log pulls (opsrob.com, dontcallseattlepd.com)
### Daily user timers that run ~/.local/bin/{opsrob,dontcall}-logs pull (see
### system_files/usr/lib/systemd/user/). `systemctl --global enable` is the
### user-unit equivalent of `systemctl enable`: it only creates the
### timers.target.wants symlinks under /etc/systemd/user, so it works at build
### time without a running user manager, and applies to every user's session.
### The scripts and their AWS profiles (opsrob-logs, dontcall-logs, in
### ~/.aws/credentials) are deliberately not part of the image - the scripts
### are tracked in the dotfiles repo and the keys are per-machine secrets.
systemctl --global enable cloudfront-logs-pull@opsrob.timer cloudfront-logs-pull@dontcall.timer

### Proton Mail local archive. Half-hourly user timer that runs mbsync to pull mail
### from Proton Mail Bridge into ~/Mail/proton (one file per message), which
### IDrive then backs up. ~/.mbsyncrc and the Bridge password come from the
### dotfiles; the service is skipped when ~/.mbsyncrc doesn't exist.
systemctl --global enable mbsync-proton.timer

### Gramps Web Sync keyring support. The Gramps Flatpak lacks the Python
### "keyring" package, so the addon asks for the password on every sync. Carry
### the pure-Python wheels here; laptop-image-gramps-keyring.service (a user
### unit) copies them into the app's home directory and grants it the Secret
### Service. Pinned by hash: bump the URL and sha256 together from PyPI.
mkdir -p /usr/share/laptop-image/gramps-keyring
while read -r sha256 path; do
    wheel="/tmp/${path##*/}"
    curl -fsSL --retry 3 --retry-all-errors -o "${wheel}" "https://files.pythonhosted.org/packages/${path}"
    echo "${sha256}  ${wheel}" | sha256sum --check -
    python3 -m zipfile -e "${wheel}" /usr/share/laptop-image/gramps-keyring
done <<'WHEELS'
be4a0b195f149690c166e850609a477c532ddbfbaed96a404d4e43f8d5e2689f 81/db/e655086b7f3a705df045bf0933bdd9c2f79bb3c97bfef1384598bb79a217/keyring-25.7.0-py3-none-any.whl
f662826b6bed8cace05e7ff873ce0f9283b5c924470fe664fff1c2f00f581790 7f/66/b15ce62552d84bbfcec9a4873ab79d993a1dd4edb922cbfccae192bd5b5f/jaraco.classes-3.4.0-py3-none-any.whl
99e3dc0060c5cbe8fcd1cdb36258e2a65ca40f1566b2033b12abb1bb44dd3c30 02/36/ecc85bc96c273dc8a11273ed4782272975e6338d4a3e9228621175edf0e3/jaraco_functools-4.6.0-py3-none-any.whl
bf8150b79a2d5d91ae48629d8b427a8f7ba0e1097dd6202a9059f29a36379535 f2/58/bc8954bda5fcda97bd7c19be11b85f91973d67a706ed4a3aec33e7de22db/jaraco_context-6.1.2-py3-none-any.whl
35a7377edd1dd6608dcb2cdf534ded55ea32d49448875ad042cd3f879fb1ded0 5d/57/3c4b1c6f2e0cc29ba023802458ea3d2a996f87085559e4a5f2192d549532/more_itertools-11.2.1-py3-none-any.whl
WHEELS
systemctl --global enable laptop-image-gramps-keyring.service

### Plymouth theme
plymouth-set-default-theme details -R

### Hardware: Realtek USB 2.5G ethernet (0bda:8156, in the Dell TB4 dock)
### is pinned to USB config 1 (r8152 driver, not cdc_ncm) by
### system_files/usr/lib/udev/rules.d/50-usb-realtek-net.rules, copied from
### ublue-os/config - Bluefin shipped it, Silverblue doesn't. Framework 12th
### Gen kernel args live in system_files/usr/lib/bootc/kargs.d/.

### Automatic image updates. Bluefin did this with its own uupd.timer;
### stock Silverblue ships with automatic updates off. "stage" downloads and
### stages new images in the background, applied on the next (user-chosen)
### reboot - same policy the Bluefin deployment reported. Flatpak updates
### are handled by GNOME Software.
sed -i 's/^#\?AutomaticUpdatePolicy=.*/AutomaticUpdatePolicy=stage/' /etc/rpm-ostreed.conf
grep -qx 'AutomaticUpdatePolicy=stage' /etc/rpm-ostreed.conf
systemctl enable rpm-ostreed-automatic.timer

#### Example for enabling a System Unit File

systemctl enable podman.socket
systemctl enable crond

### Inbound SSH. openssh-server is in the Silverblue base but sshd is off by
### default. Login policy (rob only, password allowed, no root) is in
### system_files/etc/ssh/sshd_config.d/10-laptop-image.conf; mode 0600 to match
### Fedora's own drop-ins. The FedoraWorkstation firewalld zone already
### allows the ssh service, so no firewall change is needed.
chmod 0600 /etc/ssh/sshd_config.d/10-laptop-image.conf
systemctl enable sshd.service
