# Repository Guidelines

`ik-os-next` is Interligent's developer desktop: a bootc image derived from
[Bluefin Dakota](https://github.com/projectbluefin/dakota)
(`ghcr.io/projectbluefin/dakota:stable`). It carries the same company changes
as the Fedora-based sibling `ik-os` (Bluefin-DX).

Dakota is GNOME OS, built from source with BuildStream. **It has no package
manager**: no dnf, rpm, apt or cpio, and no ImageMagick or dracut. Never add a
`dnf install`. Software reaches users as Flatpak (`flatpaks/`) or Homebrew;
the few apps baked in are downloaded and verified in the Fedora `assets`
stage, never in the image stage.

## Project Structure

- `Containerfile`: three stages. `ctx` is the build context. `assets`
  (Fedora) runs `build_files/fetch-apps.sh`, which fetches and verifies Claude
  Desktop (.deb), Sidra and teams-for-linux (RPMs), and renders the Teams
  backgrounds into `/out`. The image stage (Dakota) runs `build_files/build.sh`.
- `build_files/build.sh`: installs `/out`, then CA trust, office VPN, cosign key,
  Flatpak preinstalls, boot-splash watermark (a cpio appended to the
  initramfs, since there is no dracut), GDM logo, desktop backgrounds and the
  Teams background service. It asserts what it installs: every `ldd` resolves, every gsettings
  default reads back, and Dakota still ships the tools we rely on.
- `system_files/`: static files that mirror their destination paths.
- `flatpaks/additional-flatpaks.list`: becomes
  `/usr/share/flatpak/preinstall.d/ik-*.preinstall`. Dakota installs these
  automatically, so there is no `ujust` step.
- `system_files/usr/libexec/ik-os/install-horizon`: `ujust install-horizon`
  builds the Omnissa Horizon Client Flatpak on each machine, because we may not
  redistribute it. Never bake the RPM or the built Flatpak into the image. A
  version bump changes the URL and SHA-256 together, after checking the RPM's
  signature on Fedora (steps in the script). `ik-horizon-update.service`
  rebuilds it at login for users who have it installed.
- `system_files/usr/libexec/ik-os/install-lansweeper`: `ujust
  install-lansweeper` downloads Lansweeper's LsAgent into `/opt` and points it
  at our own Lansweeper server. Never bake it into the image, which is public.
  Not the newer IT Agent: that one needs a Lansweeper cloud site. A version bump
  changes the version and SHA-256 together (steps in the script);
  `ik-lansweeper-update.timer` then updates machines that have it installed.
  LsAgent reads software from `dpkg` or `rpm`, which Dakota lacks, so
  `libexec/ik-os/lansweeper/dpkg-query` answers its query with the image, the
  built-in apps, Flatpaks and Homebrew. Only `ls-agent.service` has it in PATH;
  never put it where other programs can find it.
- `backgrounds/`, `teams-backgrounds/`, `logos/`: company branding.

## Commands

    just build        # podman build -> localhost/ik-os-next:stable
    just lint         # shellcheck
    just check        # Justfile formatting
    just build-qcow2  # VM disk via `bootc install to-disk` (needs sudo)

bootc-image-builder doesn't work with Dakota: it runs `lsinitrd` inside the
image, and Dakota ships no dracut tools. Disk images come from
`build_files/install-to-disk.sh`, which runs `bootc install to-disk` the way
Dakota does.

The ISO is Dakota's live ISO, built in CI only by
`.github/workflows/build-iso.yml` (manual dispatch). It checks out
`projectbluefin/dakota` at `DAKOTA_REF` and runs its `scripts/pr_test.py`
(`prepare`, `resolve`, `build-iso`), which builds the ISO from the published
image by digest, boots it in QEMU and runs an install test. Dakota's scripts
are internal, not a stable interface: when bumping `DAKOTA_REF`, pick a
commit whose `daily-iso.yml` run succeeded (`gh run list -R
projectbluefin/dakota --workflow daily-iso.yml`), so its BuildStream tools
come from Dakota's public cache, and check that the `pr_test.py` arguments
haven't changed. The boot partition must stay under 256 MiB, which bounds
how much the boot-splash cpio may add to the initramfs.

## Coding Style

- Scripts start with `set -ouex pipefail` and must be shellcheck-clean at
  warning level.
- Under `pipefail`, never write `producer | grep -q`: grep exits early and the
  producer's SIGPIPE turns a match into a failure. Use `grep -q ... <<<"$(cmd)"`.
- When adding a requirement, add the build-time check that catches its absence.

## Commits

Descriptive and informal, as in `ik-os`: `added <feature>`, `bugfix <component>`.
