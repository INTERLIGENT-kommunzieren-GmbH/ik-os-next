# ADR 0025 — The default Flatpaks and Brewfile install on request, not on first boot

**Status:** accepted
**SDD:** §15, §16, §37; Rules 4, 15
**Amends:** ADR 0010 (the `flatpak` step no longer installs the approved list),
ADR 0011 (`ik-os-homebrew` no longer applies the Brewfile), ADR 0014 (still in
force; the two preinstalled Flatpaks are now the *only* applications a fresh
machine has from Flathub)

## Context

First boot installs every application in `config/desktop/system-flatpaks.list`
(55 apps, ~12 GB with their runtimes) before the login screen appears, and
`ik-os-homebrew` applies the whole company Brewfile as soon as the first account
exists. Neither was ever asked for by the person at the machine. Both are the
longest steps of provisioning by far, the Flatpak step holds GDM for up to
`TimeoutStartSec`, and both run again whenever a release changes their input.

SDD §15 and §16 require Flatpak and Homebrew to be *supported*, and §15 lets the
company *maintain* an approved list. Neither section says the list must be
installed unasked. Installing it automatically was a delivery decision, and
this ADR changes it.

## Decision

The lists stay what they are: the approved desktop and the company baseline.
They are installed when someone asks:

    ik-os install-default-flatpaks   the approved Flatpak list, system-wide
    ik-os install-default-brew       the company Brewfile, as the Homebrew owner
    ik-os install-default            both, Flatpaks first

What stays automatic is everything that makes those commands, and the store,
work:

* **Flatpak:** the `flatpak` first-boot step still adds the Flathub remote and
  fetches appstream metadata, so Bazaar shows a full catalogue on a machine that
  has installed nothing. It no longer installs applications.
* **Homebrew:** `ik-os-homebrew.service` still installs Homebrew itself when the
  first account appears, so `brew` is on PATH from the first login. It no longer
  runs `brew bundle`.
* **ADR 0014 is unchanged.** Bazaar and Mission Center are still in the image.

The install logic itself moves unchanged into `/usr/libexec/ik-os/` helpers:
the three-pass Flatpak retry and its "report what is missing" exit, and the
Homebrew tap-then-trust ordering and the `bundle check` success gate. Each
of those has its own bug behind it (ADR 0009, ADR 0010), and they apply just as
much when a person runs the command.

`ik-os install-default-brew` runs `brew` as the owner of
`/home/linuxbrew/.linuxbrew`, which is the account `ik-os-homebrew` installed it
for. From `sudo`, or from `ik-os install-default`, which needs root for the
system Flatpaks, it drops to that account with `sudo -H` so casks write into
the right `$HOME`. If Homebrew is not installed yet, it starts
`ik-os-homebrew.service` and waits for it rather than failing.

## Consequences

* **A fresh machine has no browser.** Firefox, Chrome and Brave are all
  Flatpaks (SDD §54), and so are the PDF viewer, image viewer, archive manager
  and calculator. Until `ik-os install-default` runs, the desktop is GNOME
  Files, Text Editor, Terminal, Bazaar, Mission Center and the four baked-in
  `.deb` applications. The installer's closing screen says to run the command,
  and the dash's Firefox favourite stays hidden until then, which is how GNOME
  already handles a missing favourite (`40-favorites`).
* **First boot gets much shorter.** It is now only certificates, enrolment, VPN,
  inventory, the Flathub remote and two checks, with no multi-GB download
  holding the login screen.
* **A release that adds an app no longer reaches existing machines on its own.**
  Running the command again installs whatever is missing. Both helpers skip
  what is already present, so a second run is cheap.
* **Removals are still not applied**, as before (ADR 0011).
* `ik-os diagnostics` reports how many approved Flatpaks are installed and
  whether the Brewfile is satisfied, so "the user never ran it" can be told
  apart from "it failed".
* `tests/provisioning` no longer requires the full list. It checks the remote,
  the appstream data and the preinstalled apps, and only checks the Brewfile and
  the approved list if the command has been run.

## Alternatives rejected

**Keep it automatic, but after login with a progress window.** It still
downloads 12 GB nobody asked for. The point is that installing becomes a
decision.

**A GNOME prompt on first login offering to install.** That could be added on
top of these commands later. It needs the commands either way, and a dialog
that appears at every first login is the kind of thing people click away.

**Drop the remote too.** Then Bazaar, the one app store in the image, shows
nothing until a command is run, which looks like a broken network (the reason
the appstream fetch exists at all).
