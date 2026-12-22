#!/bin/bash
# Runs inside ghcr.io/projectbluefin/dakota. Dakota has no package manager, so
# nothing here installs packages: third-party apps arrive pre-verified from the
# Fedora "assets" stage (fetch-apps.sh) under /assets, and this script installs
# them, configures the company policy and asserts that the result works.

set -ouex pipefail

### Base-image capabilities this image relies on
# Bluefin-DX (the old base) shipped these as RPMs we pinned with dnf. Dakota
# builds them from source; fail loudly if a Dakota update drops one, rather
# than shipping an image where Cowork or the VPN silently stop working.
for tool in qemu-system-x86_64 /usr/libexec/virtiofsd uuidgen update-ca-trust \
    update-desktop-database python3 openvpn gpg; do
    command -v "$tool" >/dev/null || { echo "Dakota no longer ships ${tool}" >&2; exit 1; }
done
test -e /usr/share/qemu/firmware/60-edk2-x86_64.json
test -e /usr/lib/NetworkManager/VPN/nm-openvpn-service.name

### Third-party desktop apps (Claude Desktop, Sidra, teams-for-linux)
cp -a /assets/rootfs/. /
ln -sf ../lib/sidra/sidra /usr/bin/sidra
ln -sf ../lib/teams-for-linux/teams-for-linux /usr/bin/teams-for-linux

# The Claude .deb's postinst installs the GNOME Shell search provider; maintainer
# scripts never run here, so do it ourselves. An AppArmor profile, if the .deb
# ever ships one, was unpacked to /etc/apparmor.d by fetch-apps.sh and is loaded
# at boot. Registering Anthropic's apt repo is deliberately skipped.
CLAUDE_SP="/usr/lib/claude-desktop/resources/gnome-search-provider"
install -D -m 0644 "$CLAUDE_SP/com.anthropic.Claude.search-provider.ini" \
    /usr/share/gnome-shell/search-providers/com.anthropic.Claude.search-provider.ini
install -D -m 0644 "$CLAUDE_SP/com.anthropic.Claude.SearchProvider.service" \
    /usr/share/dbus-1/services/com.anthropic.Claude.SearchProvider.service

# Electron apps need an unconfined "userns" AppArmor profile if the kernel ever
# turns on apparmor_restrict_unprivileged_userns. Dakota doesn't enable AppArmor
# at boot yet (projectbluefin/dakota#2142), and since 20261222 it no longer ships
# the abi and tunables files every profile includes. Without those a profile
# can't load, so add ours only when they are there.
if [[ -e /etc/apparmor.d/abi/4.0 && -e /etc/apparmor.d/tunables/global ]]; then
    for app in sidra teams-for-linux; do
        cat >"/etc/apparmor.d/${app}" <<EOF
abi <abi/4.0>,
include <tunables/global>

profile ${app} /usr/lib/${app}/${app} flags=(unconfined) {
  userns,

  include if exists <local/${app}>
}
EOF
        chmod 644 "/etc/apparmor.d/${app}"
        apparmor_parser --skip-kernel-load --skip-cache "/etc/apparmor.d/${app}"
    done
else
    echo "Dakota ships no AppArmor base files; skipping the Sidra and Teams profiles"
fi

# Unpacking skips dependency solving. Assert the sandbox helpers are as
# intended and every shared library resolves against Dakota.
test -u /usr/lib/claude-desktop/chrome-sandbox
test ! -u /usr/lib/sidra/chrome-sandbox
test ! -u /usr/lib/teams-for-linux/chrome-sandbox
for bin in /usr/lib/claude-desktop/claude-desktop /usr/lib/sidra/sidra \
    /usr/lib/teams-for-linux/teams-for-linux; do
    if ldd "$bin" | grep "not found"; then
        echo "${bin}: unresolved shared libraries" >&2
        exit 1
    fi
done

# Cowork needs the vhost_vsock kernel module; see the file's own comment.
install -D -m 0644 /ctx/system_files/usr/lib/modules-load.d/vhost_vsock.conf \
    /usr/lib/modules-load.d/vhost_vsock.conf
modinfo -k "$(ls /usr/lib/modules)" vhost_vsock >/dev/null

### Keep the per-user desktop database fresh
# Claude Desktop writes its own .desktop entry into ~/.local/share/applications
# without refreshing that directory's mimeinfo.cache, which breaks portal
# hand-off of its URI scheme. Rebuild the cache at every login.
install -D -m 0644 /ctx/system_files/usr/lib/systemd/user/update-user-desktop-database.service \
    /usr/lib/systemd/user/update-user-desktop-database.service
mkdir -p /usr/lib/systemd/user/default.target.wants
ln -sf ../update-user-desktop-database.service \
    /usr/lib/systemd/user/default.target.wants/update-user-desktop-database.service

### Interligent CA (CA-IK) in the system trust store
install -D -m 0644 /ctx/CA-IK.crt /etc/pki/ca-trust/source/anchors/CA-IK.crt
update-ca-trust
grep -qF "$(sed -n 2p /ctx/CA-IK.crt)" /etc/pki/tls/certs/ca-bundle.crt
# update-ca-trust leaves pem/directory-hash at 0555; Dakota ships it 0755.
# The live ISO build (build-iso.yml) copies /etc unprivileged and can't
# delete its copy of a directory it can't write, so no directory in /etc or
# /var may lack the owner's write bit.
chmod 0755 /etc/pki/ca-trust/extracted/pem/directory-hash
[ -z "$(find /etc /var -xdev -type d ! -perm -u+w)" ]

### Office VPN (OpenVPN through NetworkManager)
install -d -m 0755 /etc/openvpn/certs
install -m 0644 /ctx/certs/ik-office-ca.pem /ctx/certs/ik-office-cert.pem /etc/openvpn/certs/
install -m 0600 /ctx/certs/ik-office-key.pem /ctx/certs/ik-office-tls-crypt.pem /etc/openvpn/certs/

# NetworkManager always prompts for username and password (flags=4): no
# credentials are stored in the image. Users may save them in their keyring.
install -d -m 0700 /etc/NetworkManager/system-connections
cat >/etc/NetworkManager/system-connections/ik-office.nmconnection <<EOF
[connection]
id=ik-office
uuid=$(uuidgen)
type=vpn
autoconnect=false

[vpn]
allow-compression=no
ca=/etc/openvpn/certs/ik-office-ca.pem
cert=/etc/openvpn/certs/ik-office-cert.pem
cert-pass-flags=0
challenge-response-flags=2
cipher=AES-128-GCM
connection-type=password-tls
dev=tun
dev-type=tun
key=/etc/openvpn/certs/ik-office-key.pem
password-flags=4
port=11194
remote=80.147.28.39
remote-cert-tls=server
reneg-seconds=0
tls-cipher=TLS-ECDHE-ECDSA-WITH-AES-128-GCM-SHA256
tls-crypt=/etc/openvpn/certs/ik-office-tls-crypt.pem
tls-version-min=1.2
username-flags=4
service-type=org.freedesktop.NetworkManager.openvpn

[ipv4]
method=auto
dns=192.168.77.10;
dns-search=intern.interligent.com;rz01.interligent.com;rz02.interligent.com;projects.interligent.com;
dns-priority=-50

[ipv6]
method=auto

[proxy]
EOF
chmod 600 /etc/NetworkManager/system-connections/ik-office.nmconnection
# Dakota creates nm-openvpn through sysusers.d; the plugin drops to it.
getent passwd nm-openvpn >/dev/null

### Image signature verification key
install -D -m 0644 /ctx/system_files/etc/pki/containers/ghcr.io-interligent-kommunzieren-gmbh-ik-os-next.pub \
    /etc/pki/containers/ghcr.io-interligent-kommunzieren-gmbh-ik-os-next.pub

### Company Flatpaks
# Dakota installs system Flatpaks with flatpak-preinstall(1) from
# /usr/share/flatpak/preinstall.d, on first boot and after each update, so no
# ujust step is needed. One file per app; entries are "app/<id>[/arch/branch]".
while read -r ref; do
    [[ -z "$ref" || "$ref" == \#* ]] && continue
    IFS=/ read -r kind id _ branch <<<"$ref"
    [[ "$kind" == app || "$kind" == runtime ]] || { echo "bad flatpak ref: $ref" >&2; exit 1; }
    cat >"/usr/share/flatpak/preinstall.d/ik-${id}.preinstall" <<EOF
[Flatpak Preinstall ${id}]
Branch=${branch:-stable}
IsRuntime=$([[ "$kind" == runtime ]] && echo true || echo false)
EOF
done </ctx/flatpaks/additional-flatpaks.list

### Login screen logo
# Dakota sets its wordmark both as a gschema override and in the gdm dconf
# database; override both, sorting after Bluefin's files.
install -D -m 0644 /ctx/logos/gdm/ik-gdm-logo.png /usr/share/pixmaps/ik-gdm-logo.png
cat >/etc/dconf/db/gdm.d/02-ik-gdm-logo <<'EOF'
[org/gnome/login-screen]
logo='/usr/share/pixmaps/ik-gdm-logo.png'
EOF
dconf update

### Boot splash watermark
# Dakota's splash is the bgrt theme, which draws the firmware logo plus
# themes/spinner/watermark.png. The boot splash runs from the initramfs, so
# append the overlay archive from fetch-apps.sh to it (no dracut needed); the
# copy in /usr serves the shutdown and reboot splash. Dakota signs the kernel
# and modules, not the initramfs, so Secure Boot is unaffected.
grep -qx "Theme=bgrt" </usr/share/plymouth/plymouthd.defaults
KVER=$(ls /usr/lib/modules)
[ "$(wc -w <<<"$KVER")" -eq 1 ] || { echo "expected one kernel, found: ${KVER}" >&2; exit 1; }
INITRD="/usr/lib/modules/${KVER}/initramfs.img"
PLY_CPIO=/assets/meta/ik-plymouth.cpio
install -m 0644 /ctx/logos/plymouth/watermark.png /usr/share/plymouth/themes/spinner/watermark.png
# Each archive must start 4-byte aligned; zero padding between them is allowed.
INITRD_SIZE=$(stat -c %s "$INITRD")
head -c $(((512 - INITRD_SIZE % 512) % 512)) /dev/zero >>"$INITRD"
cat "$PLY_CPIO" >>"$INITRD"
cmp <(tail -c "$(stat -c %s "$PLY_CPIO")" "$INITRD") "$PLY_CPIO"

### Desktop backgrounds
# Every image in /ctx/backgrounds goes to /usr/share/backgrounds/ik-os and is
# registered with GNOME, so the set shows up in Settings -> Appearance. One is
# the default for new accounts: a default, not a lock. Bluefin's monthly
# wallpaper rotation leaves any non-Bluefin wallpaper alone.
BG_SRC="/ctx/backgrounds"
BG_DIR="/usr/share/backgrounds/ik-os"
DEFAULT_BG="ik-hubble.jpg"

shopt -s nullglob
BACKGROUNDS=("$BG_SRC"/*.jpg "$BG_SRC"/*.jpeg "$BG_SRC"/*.png)
shopt -u nullglob
test ${#BACKGROUNDS[@]} -gt 0

for bg in "${BACKGROUNDS[@]}"; do
    install -D -m 0644 "$bg" "${BG_DIR}/$(basename "$bg")"
done
test -f "${BG_DIR}/${DEFAULT_BG}"

# Display names come from the filename: ik-winter-forest.jpg -> "Winter Forest".
BG_XML="/usr/share/gnome-background-properties/ik-os.xml"
{
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE wallpapers SYSTEM "gnome-wp-list.dtd">'
    echo '<wallpapers>'
    for bg in "${BACKGROUNDS[@]}"; do
        bg_file="${BG_DIR}/$(basename "$bg")"
        bg_name=$(basename "$bg")
        bg_name="${bg_name%.*}"
        bg_name=$(printf '%s' "${bg_name#ik-}" | sed -e 's/-/ /g' -e 's/\b\(.\)/\u\1/g')
        printf '  <wallpaper deleted="false">\n'
        printf '    <name>%s</name>\n' "$bg_name"
        printf '    <filename>%s</filename>\n' "$bg_file"
        printf '    <filename-dark>%s</filename-dark>\n' "$bg_file"
        printf '    <options>zoom</options>\n'
        printf '    <shade_type>solid</shade_type>\n'
        printf '    <pcolor>#1a1a1a</pcolor>\n'
        printf '    <scolor>#1a1a1a</scolor>\n'
        printf '  </wallpaper>\n'
    done
    echo '</wallpapers>'
} >"$BG_XML"
chmod 644 "$BG_XML"

# A gschema override, the mechanism Bluefin uses for its own defaults
# (zz0-bluefin-*, zz1-bluefin-gdm). zz2- sorts after them, and later wins.
cat >/usr/share/glib-2.0/schemas/zz2-ik-os-modifications.gschema.override <<EOF
[org.gnome.desktop.background]
picture-uri='file://${BG_DIR}/${DEFAULT_BG}'
picture-uri-dark='file://${BG_DIR}/${DEFAULT_BG}'
picture-options='zoom'
primary-color='#1a1a1a'
secondary-color='#1a1a1a'

[org.gnome.desktop.screensaver]
picture-uri='file://${BG_DIR}/${DEFAULT_BG}'
picture-options='zoom'
primary-color='#1a1a1a'

[org.gnome.login-screen]
logo='/usr/share/pixmaps/ik-gdm-logo.png'
EOF
chmod 644 /usr/share/glib-2.0/schemas/zz2-ik-os-modifications.gschema.override
glib-compile-schemas /usr/share/glib-2.0/schemas

# Read the compiled defaults back: an override for a key that no longer exists
# is ignored silently, so compiling successfully proves nothing.
grep -qF "file://${BG_DIR}/${DEFAULT_BG}" \
    <<<"$(GSETTINGS_BACKEND=memory gsettings get org.gnome.desktop.background picture-uri)"
grep -qF "/usr/share/pixmaps/ik-gdm-logo.png" \
    <<<"$(GSETTINGS_BACKEND=memory gsettings get org.gnome.login-screen logo)"

### Teams video backgrounds
# Teams builds the picker itself and teams-for-linux can only redirect the image
# requests it makes, so a company background reaches the picker by being served
# in place of one of Microsoft's own assets (named in slots.txt). Everything
# else is proxied back to Microsoft. The images were rendered in the assets
# stage and are already under /usr/share/ik-os/teams-backgrounds.
test -s /usr/share/ik-os/teams-backgrounds/config.json
install -D -m 0755 /ctx/system_files/usr/libexec/ik-os/teams-background-server.py \
    /usr/libexec/ik-os/teams-background-server.py
install -D -m 0644 /ctx/system_files/usr/lib/systemd/system/ik-teams-backgrounds.service \
    /usr/lib/systemd/system/ik-teams-backgrounds.service
mkdir -p /usr/lib/systemd/system/multi-user.target.wants
ln -sf ../ik-teams-backgrounds.service \
    /usr/lib/systemd/system/multi-user.target.wants/ik-teams-backgrounds.service

# Company defaults for the client, merged with the user's own config (user keys
# win). multiAccount is on because people here use more than one tenant.
install -d -m 0755 /etc/teams-for-linux
cat >/etc/teams-for-linux/config.json <<'EOF'
{
  "isCustomBackgroundEnabled": true,
  "customBGServiceBaseUrl": "http://127.0.0.1:8421",
  "customBGServiceConfigFetchInterval": 0,
  "multiAccount": {
    "enabled": true
  }
}
EOF
chmod 644 /etc/teams-for-linux/config.json
python3 -c "import json;json.load(open('/etc/teams-for-linux/config.json'))"

### Omnissa Horizon Client (ujust install-horizon)
# The client is proprietary and we have no right to redistribute it, so the
# image only ships the Flatpak manifest and an installer. Each machine downloads
# the RPM from Omnissa and builds the Flatpak itself. Dakota's ujust imports
# 60-custom.just when it exists.
for tool in flatpak flatpak-builder git curl flock; do
    command -v "$tool" >/dev/null || { echo "install-horizon needs ${tool}" >&2; exit 1; }
done
install -D -m 0644 /ctx/system_files/usr/share/ik-os/horizon/com.omnissa.HorizonClient.yml \
    /usr/share/ik-os/horizon/com.omnissa.HorizonClient.yml
# Desktops ignore an icon in a size directory the hicolor theme doesn't list.
horizon_icon_dir=$(grep -oE 'hicolor/[^/]+/apps' /usr/share/ik-os/horizon/com.omnissa.HorizonClient.yml)
grep -qE "[=,]${horizon_icon_dir#hicolor/}(,|\$)" /usr/share/icons/hicolor/index.theme
install -D -m 0755 /ctx/system_files/usr/libexec/ik-os/install-horizon \
    /usr/libexec/ik-os/install-horizon
# The app has no remote to update from; this rebuilds it at login when the image
# brings a new version. It does nothing for users who never installed it.
install -D -m 0644 /ctx/system_files/usr/lib/systemd/user/ik-horizon-update.service \
    /usr/lib/systemd/user/ik-horizon-update.service
ln -sf ../ik-horizon-update.service \
    /usr/lib/systemd/user/default.target.wants/ik-horizon-update.service
XDG_RUNTIME_DIR=/tmp systemd-analyze --user verify /usr/lib/systemd/user/ik-horizon-update.service
# Ours replaces the whole file, so notice if Dakota starts shipping one.
test ! -e /usr/share/ublue-os/just/60-custom.just
install -D -m 0644 /ctx/system_files/usr/share/ublue-os/just/60-custom.just \
    /usr/share/ublue-os/just/60-custom.just
# The import is optional ("import?"), so a missing one would go unnoticed.
grep -q "libexec/ik-os/install-horizon" <<<"$(ujust --show install-horizon)"

### Lansweeper LsAgent (ujust install-lansweeper)
# Proprietary like Horizon, and it writes next to its own binaries, so each
# machine downloads it into /opt. The image ships the installer and a timer that
# updates an installed agent when the image brings a new version.
for tool in curl flock ip; do
    command -v "$tool" >/dev/null || { echo "LsAgent needs ${tool}" >&2; exit 1; }
done
# The agent is a self-contained .NET build; it loads these at run time.
for lib in libssl libgssapi_krb5 libstdc++; do
    grep -qF "${lib}.so" <<<"$(ldconfig -p)" || { echo "LsAgent needs ${lib}" >&2; exit 1; }
done
install -D -m 0755 /ctx/system_files/usr/libexec/ik-os/install-lansweeper \
    /usr/libexec/ik-os/install-lansweeper
install -m 0644 /ctx/system_files/usr/lib/systemd/system/ik-lansweeper-update.{service,timer} \
    /usr/lib/systemd/system/
mkdir -p /usr/lib/systemd/system/timers.target.wants
ln -sf ../ik-lansweeper-update.timer \
    /usr/lib/systemd/system/timers.target.wants/ik-lansweeper-update.timer
systemd-analyze verify /usr/lib/systemd/system/ik-lansweeper-update.{service,timer}
grep -q "libexec/ik-os/install-lansweeper" <<<"$(ujust --show install-lansweeper)"
# LsAgent gets its software list from dpkg or rpm, which Dakota lacks. Give it,
# through its own PATH only, a dpkg-query that lists what is really installed.
install -D -m 0644 /assets/meta/versions /usr/share/ik-os/versions
install -D -m 0755 /ctx/system_files/usr/libexec/ik-os/lansweeper/dpkg-query \
    /usr/libexec/ik-os/lansweeper/dpkg-query
install -D -m 0644 /ctx/system_files/usr/lib/systemd/system/ls-agent.service.d/ik-software.conf \
    /usr/lib/systemd/system/ls-agent.service.d/ik-software.conf
software="$(/usr/libexec/ik-os/lansweeper/dpkg-query -W)"
for app in "dakota image" claude-desktop sidra teams-for-linux; do
    grep -qE "^${app}\|[^|]*[0-9][^|]*\|" <<<"$software" ||
        { echo "${app} is missing from the Lansweeper software list" >&2; exit 1; }
done

cat /assets/meta/versions
