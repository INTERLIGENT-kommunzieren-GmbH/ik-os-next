# ik-os-next

Interligent's developer desktop, built on
[Bluefin Dakota](https://github.com/projectbluefin/dakota), the GNOME OS–based
Bluefin. It carries the same company changes as
[ik-os](https://github.com/INTERLIGENT-kommunzieren-GmbH/ik-os), which is based
on Fedora's Bluefin-DX.

Image: `ghcr.io/interligent-kommunzieren-gmbh/ik-os-next:stable`, rebuilt
weekly and on every push to `main`, and signed with cosign.

## What it adds to Dakota

- **Apps:** Claude Desktop (official .deb, signature-checked), teams-for-linux
  with company video backgrounds, Sidra. draw.io is installed as a Flatpak.
  Omnissa Horizon Client is opt-in: `ujust install-horizon` builds it as a
  Flatpak on the machine (no USB, scanner or serial redirection). Once
  installed, it is rebuilt at login when an image update brings a new version.
  Lansweeper's LsAgent is opt-in too: `ujust install-lansweeper` installs it and
  points it at the company's Lansweeper server. It reports the image version,
  built-in apps, Flatpaks and Homebrew packages. Image updates bring new
  versions, and `ujust remove-lansweeper` removes it.
- **Network:** the Interligent CA in the system trust store, and the
  `ik-office` OpenVPN connection (it prompts for credentials and stores none).
- **Branding:** the company boot-splash watermark, login-screen logo and desktop backgrounds, with
  `ik-hubble.jpg` as the default.
- **Updates:** a cosign key for verifying this image.

## Install

Dakota is not RPM-based, so there is no Anaconda ISO. The **Build live ISO**
workflow (`.github/workflows/build-iso.yml`, run it from the Actions tab)
builds Dakota's live ISO from the published `:stable` image instead. Download
`ik-os-next-stable-x86_64.iso` from the run's artifacts, write it to a USB
stick, boot it and choose "Install Bluefin". The live session and installer
carry Bluefin's branding, but the system they install is ik-os-next and
updates from `ghcr.io/interligent-kommunzieren-gmbh/ik-os-next:stable`.

The installer erases the whole disk (one ESP and one btrfs root, encrypted
and unlocked by the TPM by default). There is no partition editor and no
dual boot.

Without the ISO:

1. Install Bluefin from the Dakota ISO (`bluefin-stable-x86_64.iso` from
   projectbluefin.io).
2. Switch to this image and reboot:

       sudo bootc switch ghcr.io/interligent-kommunzieren-gmbh/ik-os-next:stable
       systemctl reboot

Moving an existing Fedora `ik-os` install over with `bootc switch` is untested.
Dakota is a different distribution (different users, groups and `/etc`), so a
fresh install is the supported path.

## Differences from ik-os

| ik-os (Bluefin-DX)                      | ik-os-next (Dakota)                                     |
|-----------------------------------------|---------------------------------------------------------|
| `dnf install mc`                        | dropped: no package manager. `brew install midnight-commander` |
| qemu, edk2-ovmf, virtiofsd via dnf      | already in Dakota; the build fails if one disappears    |
| Plymouth watermark + dracut rebuild     | watermark appended to Dakota's initramfs as a cpio overlay (no dracut) |
| `ujust install-system-flatpaks`         | `flatpak-preinstall`: automatic at boot                 |
| Docker (from bluefin-dx)                | not in Dakota: Podman, Incus and libvirt only           |
| Anaconda ISO                            | Dakota live ISO built from this image (`build-iso.yml`) |

## Build

    just build          # localhost/ik-os-next:stable
    just build-qcow2    # VM disk image (sudo)

The live ISO is built in CI only (`build-iso.yml`). Locally, the same build
is `just iso docker://<image> <origin>` in a checkout of
[projectbluefin/dakota](https://github.com/projectbluefin/dakota)
(`docs/live-iso.md`).
