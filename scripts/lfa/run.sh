#!/usr/bin/env bash
# One LFA persona inside reactivecircus/android-emulator-runner.
# Installs Termux + LFA with LFA's own Android harness, runs the scenario's
# end-to-end checks, then hands the emulator to a Claude Code agent over SSH.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LFA="$ROOT/lfa"
PERSONA="${PERSONA:?}"
API="${PERSONA_API:?}"
ARCH="${SCENARIO_ARCH:-x86_64}"
DISTRO="${SCENARIO_DISTRO:?}"
DESKTOP="${SCENARIO_DESKTOP:?}"
BACKEND="${SCENARIO_BACKEND:?}"
KIND="${SCENARIO_KIND:-install}"
ROLE="${PERSONA_ROLE:?}"
INSTANCE="${INSTANCE:-ci-$DISTRO}"
KEY="${RUNNER_TEMP:-/tmp}/termux-ssh/id_ed25519"
OUT="$ROOT/results/$PERSONA"
mkdir -p "$OUT"

# A host-side proxy lets Termux reach the mirrors even when the emulator's
# in-app resolver is dead (a real failure mode on the hosted runners). Reach
# it through `adb reverse`: 10.0.2.2 depends on the same user-mode network
# that is broken, so it can time out on these images.
PROXY_PORT=8899
export LFA_CI_HTTP_PROXY="http://127.0.0.1:$PROXY_PORT"
proxy_pid=""
cleanup() {
    [ -n "$proxy_pid" ] && kill "$proxy_pid" 2>/dev/null || true
}
trap cleanup EXIT

SSH=(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
     -o ConnectTimeout=15 -o ServerAliveInterval=15 -i "$KEY" -p 8022 termux@127.0.0.1)
SCP=(scp -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
     -i "$KEY" -P 8022)

log() { printf '\n[%s] %s\n' "$PERSONA" "$*"; }

# The emulator can be "booted" before its user-mode DNS works, and on some
# hosted runners the external resolver in -dns-server is unreachable. Wait
# until the guest resolves a name before handing it to the Termux bootstrap;
# that script then only has to cope with slow package mirrors.
wait_for_emulator_dns() {
    local _i _out
    for _i in $(seq 1 40); do
        _out="$(timeout 15 adb shell ping -c 1 -W 2 packages.termux.dev 2>&1 || true)"
        case "$_out" in
            *"unknown host"*|*"No address associated"*|*"Network is unreachable"*|"")
                ;;
            *)
                log "Emulator DNS is ready (attempt $_i)."
                return 0
                ;;
        esac
        if [ "$_i" = 6 ] || [ "$_i" = 18 ]; then
            log "Reinitialising emulator networking (attempt $_i)"
            adb shell 'svc wifi disable' >/dev/null 2>&1 || true
            sleep 2
            adb shell 'svc wifi enable' >/dev/null 2>&1 || true
        fi
        sleep 10
    done
    echo "::warning title=$PERSONA::Emulator DNS never resolved; the Termux bootstrap will retry"
    timeout 30 adb shell 'ip addr; ip route; getprop | grep -i dns' 2>&1 | tail -40 || true
    return 1
}

log "Waiting for emulator DNS"
wait_for_emulator_dns || true

# Android 7/8 kernels refuse AF_INET sockets to anything outside the `inet`
# group, and `run-as` clears supplementary groups. LFA's helper re-enters the
# app uid from a root adbd. Run it before `adb reverse`: `adb root` restarts
# adbd and drops the mapping.
if [ "$API" -lt 29 ]; then
    if _appexec="$(bash "$LFA/.github/scripts/android/enable-appexec.sh" "$API" "$ARCH")"; then
        export LFA_APPEXEC="$_appexec"
        log "Root adbd enabled for the inet group (API $API)"
    fi
fi

log "Starting the host HTTP proxy"
python3 "$LFA/.github/scripts/android/http-proxy.py" --port "$PROXY_PORT" \
    > "$OUT/proxy.log" 2>&1 &
proxy_pid=$!
for _i in $(seq 1 20); do
    (exec 3<>"/dev/tcp/127.0.0.1/$PROXY_PORT") 2>/dev/null && break
    sleep 1
done
adb reverse --remove "tcp:$PROXY_PORT" >/dev/null 2>&1 || true
if adb reverse "tcp:$PROXY_PORT" "tcp:$PROXY_PORT" >/dev/null 2>&1; then
    log "Proxy reachable through adb reverse on 127.0.0.1:$PROXY_PORT"
else
    echo "::warning title=$PERSONA::adb reverse failed; falling back to the emulator host alias"
    export LFA_CI_HTTP_PROXY="http://10.0.2.2:$PROXY_PORT"
fi

log "Installing Termux on API $API ($ARCH)"
export TERMUX_API_LEVEL="$API" TERMUX_ARCH="$ARCH"
bash "$LFA/.github/scripts/android/install-termux.sh" || exit 1
if [ "$API" -ge 26 ]; then
    bash "$LFA/.github/scripts/android/install-termux-x11.sh" || exit 1
fi
bash "$LFA/.github/scripts/android/start-termux-ssh.sh" || exit 1

log "Pushing Linux for Android"
tar --exclude=.git --exclude=.test-tmp --exclude='*.log' \
    -czf "${RUNNER_TEMP:-/tmp}/lfa-repo.tgz" -C "$LFA" .
"${SCP[@]}" "${RUNNER_TEMP:-/tmp}/lfa-repo.tgz" termux@127.0.0.1:lfa-repo.tgz >/dev/null || exit 1
"${SSH[@]}" 'rm -rf ~/lfa && mkdir -p ~/lfa && tar -xzf ~/lfa-repo.tgz -C ~/lfa && rm -f ~/lfa-repo.tgz' || exit 1

log "Running LFA scenario $KIND ($DISTRO/$DESKTOP/$BACKEND)"
# Headless emulators have no usable host GPU for virpipe; the harness asks
# for software rendering so Xvnc does not abort.
# The job timeout is the last resort. This makes a hung install fail while
# the logs are still useful enough to see where it stopped.
timeout --kill-after=60 "${E2E_TIMEOUT:-4500}" "${SSH[@]}" "cd ~/lfa && \
    http_proxy='$LFA_CI_HTTP_PROXY' https_proxy='$LFA_CI_HTTP_PROXY' \
    HTTP_PROXY='$LFA_CI_HTTP_PROXY' HTTPS_PROXY='$LFA_CI_HTTP_PROXY' \
    all_proxy='$LFA_CI_HTTP_PROXY' ALL_PROXY='$LFA_CI_HTTP_PROXY' \
    LFA_E2E_DISTRO='$DISTRO' \
    LFA_E2E_DESKTOP='$DESKTOP' \
    LFA_E2E_BACKEND='$BACKEND' \
    LFA_E2E_SCENARIO='$KIND' \
    LFA_E2E_INSTANCE='$INSTANCE' \
    LFA_VNC_PASSWORD='lfaci' \
    LFA_E2E_DIAGNOSTICS=1 \
    NEED_VIRGL=0 \
    bash tests/termux-e2e.sh" 2>&1 | tee "$OUT/e2e.log"
E2E_RC=${PIPESTATUS[0]}
printf '%s\n' "$E2E_RC" > "$OUT/e2e.rc"
# The installer log is where a slow/stuck apt or proot-distro step shows.
log "Last lines of the in-guest install log"
timeout 120 "${SSH[@]}" 'tail -n 60 "$TMPDIR/lfa-e2e/lfa-e2e-install.log" 2>/dev/null' \
    | tee "$OUT/install-tail.log" || true
log "Desktop startup logs"
timeout 120 "${SSH[@]}" 'for f in "$TMPDIR"/lfa-vnc-*.log "$TMPDIR"/lfa-x11-*.log; do
        [ -f "$f" ] || continue
        echo "== $f"; tail -n 40 "$f"
    done
    for d in "$PREFIX"/var/lib/proot-distro/installed-rootfs/* \
             "$PREFIX"/var/lib/proot-distro/containers/*/rootfs; do
        for h in "$d"/home/*/start-linux-session.log "$d"/root/start-linux-session.log \
                 "$d"/home/*/.vnc-xvnc.log; do
            [ -f "$h" ] || continue
            echo "== $h"; tail -n 30 "$h"
        done
    done' | tee "$OUT/desktop-tail.log" || true
if [ "$E2E_RC" != 0 ]; then
    echo "::warning title=$PERSONA::$PERSONA: LFA E2E scenario exited $E2E_RC; the agent will inspect it"
else
    log "LFA scenario passed"
fi

# A small, plain-text snapshot for every persona, even without a model.
timeout 180 "${SSH[@]}" "cd ~/lfa && ./install_linux.sh --cli bridge status '$INSTANCE' && \
    ./install_linux.sh --cli bridge doctor '$INSTANCE'" > "$OUT/bridge.txt" 2>&1 || true

if [ "${RUN_AGENT:-true}" != "true" ]; then
    log "Agent disabled (agent=false): install and scenario only"
    timeout 30 adb exec-out screencap -p > "$OUT/final-screen.png" 2>/dev/null || true
    exit "$E2E_RC"
fi

if ! command -v claude >/dev/null 2>&1; then
    echo "::error title=$PERSONA::claude is not installed"
    exit 1
fi

# shellcheck source=/dev/null
source "$ROOT/scripts/llm_env.sh" || exit 1
export TERMUX_SSH_KEY="$KEY" TERMUX_SSH_PORT=8022 TERMUX_SSH_USER=termux
export PERSONA API ROLE DISTRO DESKTOP BACKEND INSTANCE

ALLOWED="Bash(ssh:*),Bash(scp:*),Bash(adb:*),Bash(cat:*),Bash(ls:*),Bash(mkdir:*),Bash(sleep:*),Bash(grep:*),Bash(head:*),Bash(tail:*),Bash(awk:*),Read(briefs/**),Read(personas-lfa.json),Read(results/**),Write(./results/**),Edit(./results/**)"
PROMPT="$(printf 'Persona: %s\nAndroid API: %s\nRole: %s\nDistro: %s\nDesktop: %s\nBackend: %s\nInstance: %s\n\n' \
    "$PERSONA" "$API" "$ROLE" "$DISTRO" "$DESKTOP" "$BACKEND" "$INSTANCE"
    cat "$ROOT/briefs/lfa.md")"

log "Starting the agent"
cd "$ROOT" || exit 1
claude -p "$PROMPT" --model "${MODEL:-sonnet}" --max-turns 90 \
    --output-format json --tools "${AGENT_TOOLS:-Bash,Read,Write,Edit}" \
    --allowedTools "$ALLOWED" \
    > "$OUT/agent-output.json" 2> "$OUT/agent-errors.txt"
AGENT_RC=$?
printf '%s\n' "$AGENT_RC" > "$OUT/agent.rc"
python3 "$ROOT/scripts/agent_status.py" \
    "$OUT/agent-output.json" "$OUT/agent-errors.txt" "$PERSONA" || true

timeout 30 adb exec-out screencap -p > "$OUT/final-screen.png" 2>/dev/null || true

# Keep the last terminal state in the encrypted results, not in the public log.
timeout 120 "${SSH[@]}" "cd ~/lfa && ./install_linux.sh --cli status -i '$INSTANCE' --json" \
    > "$OUT/status.json" 2>&1 || true

log "Finished (scenario $E2E_RC, agent $AGENT_RC)"
exit 0
