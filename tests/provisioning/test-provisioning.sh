#!/bin/bash
# Provisioning that cannot be ordered by boot targets (SDD §16, §17, §23, §37).
#
# gnome-initial-setup creates the first account from inside the GDM session,
# long after multi-user.target. Anything needing a user must therefore be
# triggered by the account appearing, not by boot ordering. Every check here
# exists because that went wrong once — see docs/development.md.
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"
echo "== provisioning =="

USER_NAME=${SUDO_USER:-${USER:-$(id -un)}}

echo "-- hostname --"
# The image ships the placeholder "ik-os"; ik-os-hostname.service replaces it
# before the login prompt, so seeing the placeholder means it never ran.
check "hostname is not the image placeholder" \
    bash -c '[ "$(hostnamectl --static)" != "ik-os" ]'
check "hostname was derived by ik-os"        bash -c 'hostnamectl --static | grep -q "^ik-"'
# libnss-myhostname is what stops sudo printing "unable to resolve host <name>"
# and pausing on every invocation.
check "the machine can resolve its own name" \
    bash -c 'getent hosts "$(hostnamectl --static)"'
check "sudo does not warn about the host" \
    bash -c '! sudo -n true 2>&1 | grep -q "unable to resolve host"'

echo "-- group membership (SDD §17, §23) --"
check "user is in the docker group"          bash -c "id -nG '$USER_NAME' | tr ' ' '\n' | grep -qx docker"
check "user is in the lpadmin group"         bash -c "id -nG '$USER_NAME' | tr ' ' '\n' | grep -qx lpadmin"
check "docker works without sudo"            bash -c 'docker version >/dev/null'

echo "-- Homebrew (SDD §16) --"
check "brew is installed"                    test -x /home/linuxbrew/.linuxbrew/bin/brew
# Debian comments out the profile.d loop in /etc/bash.bashrc, so a login-shell
# snippet alone leaves brew missing in every GNOME Terminal.
check "brew is on PATH in a non-login shell" \
    bash -ic 'command -v brew >/dev/null'
# ADR 0025 — the Brewfile is applied only by `ik-os install-default-brew`, so
# an unsatisfied one on a machine where nobody ran it is the expected state.
brewfile_satisfied() {
    local brew=/home/linuxbrew/.linuxbrew/bin/brew
    [[ -x "$brew" ]] || return 1
    sudo -H -u "$(stat -c %U /home/linuxbrew/.linuxbrew)" HOMEBREW_NO_AUTO_UPDATE=1 \
        "$brew" bundle check --file=/usr/share/ik-os/Brewfile >/dev/null 2>&1
}
if brewfile_satisfied; then
    ok "the company Brewfile is satisfied"
else
    skip "the company Brewfile is satisfied" "not installed — run ik-os install-default-brew"
fi
check "first-account setup applied no Brewfile" \
    bash -c '! grep -q "bundle install" /usr/libexec/ik-os/ik-os-homebrew'

echo "-- Flatpak (SDD §15) --"
check "flathub remote configured"            bash -c 'flatpak remotes --system | grep -q flathub'
check "flathub is reachable"                 bash -c 'timeout 60 flatpak remote-ls --system flathub >/dev/null'
# ADR 0014 — these ship in the image, so they are there before anyone asks.
preinstalled_flatpaks_present() {
    local ref
    while IFS= read -r ref; do
        flatpak info --system "$ref" >/dev/null 2>&1 || return 1
    done < <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' /usr/share/ik-os/preinstalled-flatpaks.list | grep -v '^$')
}
check "the preinstalled Flatpaks are present" preinstalled_flatpaks_present
# ADR 0025 — the rest of the approved list installs only on
# `ik-os install-default-flatpaks`; until then missing apps are expected.
flatpaks_installed() {
    local list=/usr/share/ik-os/system-flatpaks.list ref
    [[ -r "$list" ]] || return 0
    while IFS= read -r ref; do
        flatpak info --system "$ref" >/dev/null 2>&1 || return 1
    done < <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$list" | grep -v '^$')
    return 0
}
if flatpaks_installed; then
    ok "every approved Flatpak is installed"
else
    skip "every approved Flatpak is installed" "not installed — run ik-os install-default-flatpaks"
fi
# Apps can all be installed and the app store still show nothing: searching
# needs appstream metadata, which installing apps does not fetch.
check "appstream metadata is present" \
    bash -c "compgen -G '/var/lib/flatpak/appstream/flathub/*/*' >/dev/null"
check "flatpak search returns results"       bash -c 'timeout 60 flatpak search drawio | grep -q drawio'

echo "-- Teams video backgrounds (ADR 0020) --"
# Teams is a packaged application here, not a Flatpak, because the company
# backgrounds are configured through /etc/teams-for-linux/config.json and a
# Flatpak cannot read /etc. Both at once is the state to catch: two launcher
# entries, two profiles, and the settings only reaching one of them. A fresh
# install cannot reach it -- the id is out of the list -- but a machine migrated
# from Bluefin keeps whatever /var/lib/flatpak already held.
check "the Flathub build is gone" \
    bash -c '! flatpak info --system com.github.IsmaelMartinez.teams_for_linux >/dev/null 2>&1'
check "teams-for-linux is installed"         test -x /usr/bin/teams-for-linux
# The picker fetches its images over this socket. If the service is down the
# company tiles quietly fall back to Microsoft's own assets, so a dead service
# looks like "the backgrounds were never added" rather than like a failure.
check "the backgrounds service is running" \
    bash -c 'systemctl is-active --quiet ik-os-teams-backgrounds.service'
check "it is listening on 127.0.0.1:8421" \
    bash -c 'ss -ltn 2>/dev/null | grep -q "127.0.0.1:8421"'
# Not just listening: serving. This is the request Teams makes for the first
# slot, and the CORS header is the part that took an afternoon to find -- the
# picker draws the image into a canvas and silently refuses to apply it without
# the header, with nothing logged anywhere.
teams_background_is_served() {
    local slot headers
    slot=$(grep -v '^[[:space:]]*#' /usr/share/ik-os/teams-backgrounds/slots.txt \
           | grep -v '^[[:space:]]*$' | head -1)
    headers=$(curl -fsS -I --max-time 5 "http://127.0.0.1:8421/${slot}.jpg" 2>/dev/null) || return 1
    grep -qi '^content-type: *image/jpeg' <<<"$headers" || return 1
    grep -qi '^access-control-allow-origin:' <<<"$headers"
}
check "a company background is served with CORS" teams_background_is_served
check "the client reads the company defaults" \
    bash -c 'grep -q "127.0.0.1:8421" /etc/teams-for-linux/config.json'

echo "-- units must stay re-runnable --"
# RemainAfterExit on a .path-triggered oneshot leaves it active after the
# boot-time no-op run, and systemd then ignores every later trigger. That is
# how Homebrew came to never install.
for u in ik-os-user-groups ik-os-homebrew; do
    check "${u} is not stuck active" \
        bash -c "[ \"\$(systemctl show -p RemainAfterExit --value ${u}.service)\" != yes ]"
    check "${u} did not fail"        bash -c "! systemctl is-failed --quiet ${u}.service"
done
check "ik-os-hostname did not fail"          bash -c '! systemctl is-failed --quiet ik-os-hostname.service'

echo "-- user-visible progress --"
# Post-login provisioning is invisible without this: the desktop looks idle
# while hundreds of megabytes download.
check "notify helper present"                test -x /usr/libexec/ik-os/ik-os-notify
check "notify-send installed"                command -v notify-send
check "progress renderer present"            test -x /usr/libexec/ik-os/ik-os-provisioning-monitor
check "zenity present"                       command -v zenity
# A user unit, because the system services doing this work are triggered by the
# account being created -- before that account has a session to draw in.
check "progress unit enabled for the session" \
    test -L /usr/lib/systemd/user/graphical-session.target.wants/ik-os-provisioning.service
# The status file the renderer reads. state=done is the resting state once
# Homebrew is installed; anything else means work or a failure.
STATUS=/run/ik-os/provisioning.status
check "provisioning state was published"     test -s "$STATUS"
provisioning_settled() {
    [[ -r "$STATUS" ]] || return 1
    grep -qx 'state=done' "$STATUS"
}
check "provisioning reached a done state"    provisioning_settled

echo "-- no failed units --"
# systemd-networkd-wait-online failing after a 2-minute timeout was invisible
# except as "degraded" — and it was silently adding those 2 minutes to boot.
check "system is not degraded"               bash -c '[ "$(systemctl is-system-running)" != degraded ]'
no_failed_units() { [[ -z "$(systemctl --failed --no-legend --no-pager)" ]]; }
check "no failed system units"               no_failed_units

echo "-- first boot --"
firstboot_clean() { ! compgen -G '/var/lib/ik-os/firstboot/*.failed' >/dev/null; }
check "no first-boot step failed"            firstboot_clean

echo "-- asset inventory (SDD §38, ADR 0017) --"
# The point of this block: "installed" and "reporting" are different states, and
# on a laptop off the VPN the correct state is installed-but-not-reporting. The
# hard checks cover configuration; anything needing the server degrades to
# manual() rather than failing a healthy machine.
LS_PREFIX=/var/opt/LansweeperAgent
LS_INI="${LS_PREFIX}/LsAgent.ini"
# Sourced through a variable, not a literal path: with `shellcheck -x` an
# unresolvable absolute source makes shellcheck discard the definitions it
# already resolved from lib.sh, and every check() above this line then reports
# SC2218. Same shape as scripts/diagnostics/ik-os.
LS_POLICY=/usr/lib/ik-os/policy.env
# shellcheck disable=SC1090
[[ -r "$LS_POLICY" ]] && . "$LS_POLICY"

lansweeper_unit() {
    local u
    for u in ls-agent LansweeperAgentService lsagent LsAgentService; do
        systemctl cat "${u}.service" >/dev/null 2>&1 && { printf '%s.service' "$u"; return 0; }
    done
    return 1
}
ini_field() {
    [[ -r "$LS_INI" ]] || return 1
    awk -F= -v k="$1" 'tolower($1) ~ "^[[:space:]]*" k "[[:space:]]*$" {
        gsub(/[[:space:]]/, "", $2); print $2; exit }' "$LS_INI"
}
lansweeper_reachable() {
    [[ -n "${LANSWEEPER_SERVER:-}" ]] || return 1
    timeout 3 bash -c "exec 3<>/dev/tcp/${LANSWEEPER_SERVER}/${LANSWEEPER_PORT:-9524}" 2>/dev/null
}

if [[ "${LANSWEEPER_ENABLED:-false}" != "true" ]]; then
    skip "asset inventory" "disabled by policy"
else
    check "the agent is installed"               test -d "$LS_PREFIX"
    check "the agent config exists"              test -s "$LS_INI"
    # Plain functions, not bash -c: a subshell does not inherit these helpers,
    # so the check would pass or fail for the wrong reason.
    points_at_configured_server() {
        [[ "$(ini_field server)" == "${LANSWEEPER_SERVER}" ]]
    }
    check "it points at the configured server"   points_at_configured_server
    vendor_service_running() {
        local u; u=$(lansweeper_unit) || return 1
        systemctl is-active --quiet "$u"
    }
    check "the vendor service is running"        vendor_service_running
    # The vendor unit hardcodes ExecStart=/opt/LansweeperAgent/LSAgent no matter
    # what --prefix it was given, and that resolves only because /opt is a
    # symlink to var/opt here (ADR 0017, and the same property ADR 0008 needs).
    # Assert the path it names, so the day that assumption breaks shows up here
    # rather than as an agent that silently never scans.
    vendor_execstart_resolves() {
        local u p
        u=$(lansweeper_unit) || return 1
        p=$(systemctl show -p ExecStart --value "$u" 2>/dev/null \
            | sed -n 's/.*path=\([^ ;]*\).*/\1/p')
        [[ -n "$p" ]] || return 1
        [[ -x "$p" ]]
    }
    check "the unit's ExecStart path resolves"    vendor_execstart_resolves
    # SDD §50 — the agent pushes outbound; it must not start listening.
    port_is_not_listening() {
        local out; out=$(ss -ltn 2>/dev/null) || true
        ! grep -qE "[:.]${LANSWEEPER_PORT:-9524}[[:space:]]" <<<"$out"
    }
    check "the agent opened no listening port"   port_is_not_listening
    # The install step must NOT have failed just because the server was
    # unreachable — that is the whole design and the easiest thing to regress.
    check "the install step did not fail" \
        test ! -e /var/lib/ik-os/firstboot/lansweeper.failed
    check "the reporting unit can re-run" \
        bash -c '[ "$(systemctl show -p RemainAfterExit --value ik-os-lansweeper-report.service)" != yes ]'
    check "the reporting unit is not failed" \
        bash -c '! systemctl is-failed --quiet ik-os-lansweeper-report.service'

    # Everything below needs the scanning server, so it is conditional by design.
    if lansweeper_reachable; then
        ok "the scanning server is reachable"
        check "a reachability stamp was written" test -s /var/lib/ik-os/lansweeper/last-reachable
        # AssetId is assigned by the server on the first accepted report, so it
        # can lag the probe by up to one scan interval (minimum one hour).
        if [[ -n "$(ini_field assetid)" ]]; then
            ok "the server assigned an AssetId"
        else
            manual "AssetId assigned — reachable but not yet reported; recheck after one scan interval"
        fi
    else
        manual "the scanning server is reachable — needs the ik-office or datacenter VPN"
        manual "this device appears in Lansweeper — verify in the console"
    fi
fi

echo "-- provisioning re-runs per image, not per boot --"
STATE=/var/lib/ik-os/firstboot
# The stamp that decides whether the setup splash is shown. Absent means the
# first-boot run never reached its end.
check "the run recorded its image"           test -s "${STATE}/.last-run-image"

booted_image() {
    bootc status --json 2>/dev/null \
        | jq -r '.status.booted.image.imageDigest // empty' 2>/dev/null
}
last_run_is_current() {
    local booted; booted=$(booted_image)
    [[ -n "$booted" ]] || return 0   # not a bootc deployment; nothing to compare
    [[ "$(cat "${STATE}/.last-run-image")" == "$booted" ]]
}
check "the recorded image is the booted one"  last_run_is_current

# An empty stamp is the bug this replaced: /var survives a bootc update, so a
# stamp that names no image can never expire and the machine keeps the Flatpak
# list it first booted with forever.
image_stamps_are_stamped() {
    local f n
    for n in enrollment vpn lansweeper flatpak verify-docker verify-cups; do
        f="${STATE}/${n}.done"
        [[ -e "$f" ]] || continue
        [[ -s "$f" ]] || return 1
    done
}
check "image-scoped stamps name an image"    image_stamps_are_stamped

# The symptom being fixed: "Setting up this machine" on every single boot. A
# settled machine must do nothing and touch plymouth not at all. Run it with a
# plymouth shim ahead on PATH so a call would be recorded rather than drawn.
rerun_is_a_noop() {
    local d out run_rc verdict
    d=$(mktemp -d) || return 1
    printf '#!/bin/sh\necho called >> %s/hit\nexit 0\n' "$d" > "$d/plymouth"
    chmod +x "$d/plymouth"
    out=$(PATH="$d:$PATH" timeout 60 /usr/libexec/ik-os/ik-os-firstboot 2>&1)
    run_rc=$?
    verdict=1
    if (( run_rc == 0 )) && [[ ! -e "$d/hit" ]] \
       && grep -q "nothing to do for image" <<<"$out"; then
        verdict=0
    fi
    rm -rf "$d"
    return "$verdict"
}
check "a re-run does nothing and shows nothing" rerun_is_a_noop

summary
