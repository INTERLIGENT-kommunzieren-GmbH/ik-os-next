#!/bin/bash
# Runs in the Fedora "assets" stage, never in the image.
#
# Dakota is assembled from source with BuildStream and ships no package
# manager: no dnf, no rpm, no cpio and no ImageMagick. Everything that needs
# those tools happens here, and the result is a staging tree under /out that
# build.sh copies into the image. Only verified payloads reach /out.

set -ouex pipefail

dnf5 install -y --setopt=install_weak_deps=False \
    gnupg2 binutils cpio ImageMagick python3

OUT=/out
mkdir -p "$OUT/rootfs" "$OUT/meta"

### Claude Desktop (official Anthropic build, always newest)
# Anthropic publishes Claude Desktop for Linux only as a .deb. There is no
# official RPM or Flatpak, so we unpack their published package.
# Trust chain: committed key fingerprint -> signed (In)Release -> Packages index
# checksum -> .deb checksum. Nothing here trusts plain HTTPS alone.
CLAUDE_REPO="https://downloads.claude.ai/claude-desktop/apt/stable"
CLAUDE_KEY_FPR="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
CLAUDE_WORK="/tmp/claude-desktop"
mkdir -p "$CLAUDE_WORK"
export GNUPGHOME="$CLAUDE_WORK/gnupg"
mkdir -m 700 "$GNUPGHOME"

# 1. Release signing key, checked against the fingerprint above.
gpg --show-keys --with-colons --fingerprint /ctx/certs/claude-desktop-archive-keyring.asc \
    >"$CLAUDE_WORK/key.colons"
grep -q "^fpr:::::::::${CLAUDE_KEY_FPR}:" "$CLAUDE_WORK/key.colons"
gpg --dearmor -o "$CLAUDE_WORK/key.gpg" /ctx/certs/claude-desktop-archive-keyring.asc

# 2. Signed repository index. Prefer the inline-signed InRelease and fall back to
#    Release + detached Release.gpg when it is missing or its signature is bad
#    (Anthropic has published such an InRelease). Either way
#    $CLAUDE_WORK/InRelease ends up holding only verified content.
if ! { curl -fsSL -o "$CLAUDE_WORK/InRelease" "$CLAUDE_REPO/dists/stable/InRelease" &&
    gpgv --keyring "$CLAUDE_WORK/key.gpg" "$CLAUDE_WORK/InRelease"; }; then
    curl -fsSL -o "$CLAUDE_WORK/Release" "$CLAUDE_REPO/dists/stable/Release"
    curl -fsSL -o "$CLAUDE_WORK/Release.gpg" "$CLAUDE_REPO/dists/stable/Release.gpg"
    gpgv --keyring "$CLAUDE_WORK/key.gpg" "$CLAUDE_WORK/Release.gpg" "$CLAUDE_WORK/Release"
    mv "$CLAUDE_WORK/Release" "$CLAUDE_WORK/InRelease"
fi

# 3. Package list, checked against the signed index. The /^[^[:space:]]/ reset
#    keeps the match inside the SHA256 block; SHA512 lists the same filename.
curl -fsSL -o "$CLAUDE_WORK/Packages" "$CLAUDE_REPO/dists/stable/main/binary-amd64/Packages"
CLAUDE_PKG_SHA=$(awk '/^SHA256:/{s=1;next} /^[^[:space:]]/{s=0}
    s && $3=="main/binary-amd64/Packages"{print $1; exit}' "$CLAUDE_WORK/InRelease")
echo "${CLAUDE_PKG_SHA}  ${CLAUDE_WORK}/Packages" | sha256sum -c -

# 4. Newest version in that list, with its filename and checksum.
read -r CLAUDE_VERSION CLAUDE_SHA256 CLAUDE_FILENAME <<<"$(awk -v RS='' '
    { ver=""; sha=""; fn=""; n=split($0, L, "\n")
      for (i=1; i<=n; i++) {
          if (L[i] ~ /^Version: /)  ver = substr(L[i], 10)
          if (L[i] ~ /^SHA256: /)   sha = substr(L[i], 9)
          if (L[i] ~ /^Filename: /) fn  = substr(L[i], 11)
      }
      if (ver != "" && sha != "" && fn != "") print ver, sha, fn
    }' "$CLAUDE_WORK/Packages" | sort -V -k1,1 | tail -1)"
echo "Fetched Claude Desktop ${CLAUDE_VERSION}"
echo "claude-desktop ${CLAUDE_VERSION}" >>"$OUT/meta/versions"

# 5. The package itself.
curl -fsSL -o "$CLAUDE_WORK/claude-desktop.deb" "${CLAUDE_REPO}/${CLAUDE_FILENAME}"
echo "${CLAUDE_SHA256}  ${CLAUDE_WORK}/claude-desktop.deb" | sha256sum -c -

# 6. Unpack the payload. Everything lands under /usr; tar keeps the setuid bit
#    on chrome-sandbox. Debian's lintian overrides are dropped. The AppArmor
#    profile under /etc is kept: Dakota, unlike Fedora, runs AppArmor.
(cd "$CLAUDE_WORK" && ar x claude-desktop.deb)
tar --extract --file "$CLAUDE_WORK"/data.tar.* --directory "$OUT/rootfs" \
    --same-permissions --same-owner --exclude='./usr/share/lintian*' ./usr
mkdir -p "$CLAUDE_WORK/data"
tar --extract --file "$CLAUDE_WORK"/data.tar.* --directory "$CLAUDE_WORK/data"
if [ -d "$CLAUDE_WORK/data/etc/apparmor.d" ]; then
    mkdir -p "$OUT/rootfs/etc/apparmor.d"
    cp -a "$CLAUDE_WORK/data/etc/apparmor.d/." "$OUT/rootfs/etc/apparmor.d/"
fi
test -u "$OUT/rootfs/usr/lib/claude-desktop/chrome-sandbox"

unset GNUPGHOME
rm -rf "$CLAUDE_WORK"

### Unsigned GitHub-release RPMs
# Sidra and teams-for-linux ship unsigned RPMs on GitHub Releases: no repo and
# no published checksums, so the only integrity check available is the RPM's
# own header/payload digests (catches a corrupted download, not tampering).
# The tag comes from the /releases/latest redirect rather than the GitHub API,
# which avoids the API's 60 req/h unauthenticated rate limit on CI runners.
#
# Both install to /opt, a symlink to /var/opt on a bootc system, and bootc never
# updates /var from the image on deployed systems. The payload is relocated into
# /usr/lib/<name> instead.
fetch_release_rpm() {
    local repo=$1 name=$2 url_template=$3 work tag url
    work="/tmp/$name"
    mkdir -p "$work"
    tag=$(curl -fsS -o /dev/null -w '%{redirect_url}' \
        "https://github.com/${repo}/releases/latest" | sed 's|.*/tag/||')
    test -n "$tag"
    echo "Fetched ${name} ${tag}"
    echo "${name} ${tag}" >>"$OUT/meta/versions"
    url=${url_template//@TAG@/$tag}
    url=${url//@VER@/${tag#v}}
    curl -fsSL -o "$work/pkg.rpm" "$url"
    rpm -K --nosignature "$work/pkg.rpm"
    (cd "$work" && rpm2cpio pkg.rpm | cpio -idm --quiet)
}

fetch_release_rpm wimpysworld/sidra sidra \
    "https://github.com/wimpysworld/sidra/releases/download/@TAG@/Sidra-@TAG@-linux-x86_64.rpm"
mkdir -p "$OUT/rootfs/usr/lib/sidra" "$OUT/rootfs/usr/share/applications"
cp -a /tmp/sidra/opt/Sidra/. "$OUT/rootfs/usr/lib/sidra/"
install -m 0644 /tmp/sidra/usr/share/applications/sidra.desktop "$OUT/rootfs/usr/share/applications/"
sed -i 's|^Exec=/opt/Sidra/sidra|Exec=/usr/bin/sidra|' "$OUT/rootfs/usr/share/applications/sidra.desktop"
grep -q '^Exec=/usr/bin/sidra' "$OUT/rootfs/usr/share/applications/sidra.desktop"
(cd /tmp/sidra/usr/share && find icons -name sidra.png -exec install -D -m 0644 {} "$OUT/rootfs/usr/share/{}" \;)

fetch_release_rpm IsmaelMartinez/teams-for-linux teams-for-linux \
    "https://github.com/IsmaelMartinez/teams-for-linux/releases/download/@TAG@/teams-for-linux-@VER@.x86_64.rpm"
mkdir -p "$OUT/rootfs/usr/lib/teams-for-linux"
cp -a /tmp/teams-for-linux/opt/teams-for-linux/. "$OUT/rootfs/usr/lib/teams-for-linux/"
TFL_DESKTOP="$OUT/rootfs/usr/share/applications/teams-for-linux.desktop"
install -m 0644 /tmp/teams-for-linux/usr/share/applications/teams-for-linux.desktop "$TFL_DESKTOP"
sed -i 's|/opt/teams-for-linux/teams-for-linux|/usr/bin/teams-for-linux|g' "$TFL_DESKTOP"
# Upstream's entry forces --ozone-platform=x11, so the app would run through
# XWayland: blurry on fractional scaling. The hint lets Electron pick Wayland
# when there is a Wayland session and fall back to X11 otherwise.
sed -i 's|--ozone-platform=x11|--ozone-platform-hint=auto|g' "$TFL_DESKTOP"
grep -q '/usr/bin/teams-for-linux' "$TFL_DESKTOP"
if grep -q 'ozone-platform=x11' "$TFL_DESKTOP"; then
    echo "teams-for-linux: XWayland flag survived the rewrite" >&2
    exit 1
fi
(cd /tmp/teams-for-linux/usr/share && find icons -name teams-for-linux.png \
    -exec install -D -m 0644 {} "$OUT/rootfs/usr/share/{}" \;)

# Unprivileged user namespaces work on Dakota, so Chromium uses the userns
# sandbox and these SUID helpers must not be setuid. This mirrors what the
# RPMs' postinstall scriptlets decide at install time, which never run here.
chmod 0755 "$OUT/rootfs/usr/lib/sidra/chrome-sandbox" \
    "$OUT/rootfs/usr/lib/teams-for-linux/chrome-sandbox"

### Interligent Teams video backgrounds
# Teams wants ~1920x1080 for the background and ~280x158 for the picker
# thumbnail; sources are centre-cropped to 16:9. Rendered here because Dakota
# ships no ImageMagick.
TBG_SRC="/ctx/teams-backgrounds"
TBG_DIR="$OUT/rootfs/usr/share/ik-os/teams-backgrounds"
mkdir -p "$TBG_DIR"

shopt -s nullglob
TEAMS_BGS=("$TBG_SRC"/*.jpg "$TBG_SRC"/*.jpeg "$TBG_SRC"/*.png)
shopt -u nullglob
test ${#TEAMS_BGS[@]} -gt 0

for tbg in "${TEAMS_BGS[@]}"; do
    tbg_name=$(basename "$tbg")
    tbg_name="${tbg_name%.*}"
    magick "$tbg" -resize 1920x1080^ -gravity center -extent 1920x1080 \
        -quality 88 "${TBG_DIR}/${tbg_name}.jpg"
    magick "$tbg" -resize 280x158^ -gravity center -extent 280x158 \
        -quality 85 "${TBG_DIR}/${tbg_name}-thumb.jpg"
done
install -m 0644 "${TBG_SRC}/slots.txt" "${TBG_DIR}/slots.txt"
chmod 644 "${TBG_DIR}"/*.jpg

# One Microsoft asset can only be taken over by one image. Fail the build
# rather than let an image silently never appear in the picker.
TBG_SLOTS=$(grep -cv '^[[:space:]]*#\|^[[:space:]]*$' "${TBG_DIR}/slots.txt")
if [ "$TBG_SLOTS" -lt "${#TEAMS_BGS[@]}" ]; then
    echo "only ${TBG_SLOTS} slots in slots.txt for ${#TEAMS_BGS[@]} images" >&2
    exit 1
fi

# teams-for-linux fetches this manifest once at startup. It must be a bare
# JSON array: the app iterates whatever it parses.
python3 - "$TBG_DIR" <<'PYEOF'
import json, os, sys
root = sys.argv[1]
names = sorted(f[:-4] for f in os.listdir(root)
               if f.endswith(".jpg") and not f.endswith("-thumb.jpg"))
json.dump([{"filetype": "jpg", "id": n,
            "name": n.removeprefix("ik-").replace("-", " ").title(),
            "src": f"/{n}.jpg", "thumb_src": f"/{n}-thumb.jpg"} for n in names],
          open(os.path.join(root, "config.json"), "w"), indent=2)
PYEOF
chmod 644 "${TBG_DIR}/config.json"

### Boot splash watermark, as an initramfs overlay
# Dakota builds its initramfs from source and ships no dracut to rebuild it.
# The kernel unpacks concatenated cpio archives in order, later files winning,
# so build.sh appends this archive to Dakota's initramfs.img. Plymouth starts
# in the initramfs, so that is where the boot splash reads its watermark from.
PLY_ROOT=/tmp/plymouth-overlay
install -D -m 0644 /ctx/logos/plymouth/watermark.png \
    "${PLY_ROOT}/usr/share/plymouth/themes/spinner/watermark.png"
(cd "$PLY_ROOT" && find usr -print | LC_ALL=C sort |
    cpio -o -H newc -R 0:0 --reproducible) >"$OUT/meta/ik-plymouth.cpio"
grep -qx "usr/share/plymouth/themes/spinner/watermark.png" \
    <<<"$(cpio -it <"$OUT/meta/ik-plymouth.cpio")"

cat "$OUT/meta/versions"
