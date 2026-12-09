# LFA agent testers

AI testers for [Linux for Android](https://github.com/pdev-labs/Linux-For-Android):
each job installs Termux and LFA on an Android emulator with LFA's own Android
harness, then a Claude Code agent uses the installed system over SSH, finds
broken flows, and writes a report with screenshots.

This repo is built from [mobile-agent-testers](https://github.com/pierridotite/mobile-agent-testers)
(MIT), but LFA is not an APK: there is no app build or UI tap loop. The agent
drives the Termux shell and the guest distro, and checks the `/proc`/`/dev`
bridge, root versus user accounts, desktops, and the start menu.

## Matrix

| Persona | Android | Distro / desktop / backend | Account |
| --- | --- | --- | --- |
| `api24-root` | 24 (legacy) | Debian / XFCE / VNC | root |
| `api24-user` | 24 (legacy) | Debian / XFCE / VNC | Linux user |
| `api26-root` | 26 | Ubuntu / XFCE / X11 | root |
| `api26-user` | 26 | Ubuntu / XFCE / X11 | Linux user |
| `api33-root` | 33 | Debian / XFCE / VNC | root |
| `api33-user` | 33 | Debian / XFCE / VNC | Linux user |
| `api36-root` | 36 | Ubuntu / XFCE / VNC | root |
| `api36-user` | 36 | Ubuntu / XFCE / VNC | Linux user |

Android 24 is the oldest supported path and VNC only. Android below 24 is
outside this matrix (LFA's own CI covers it with the pinned Termux 0.118.0).
Android 26 is the first Termux:X11 path. `personas-lfa.json` defines the
matrix; the workflow builds it from that file. To run one persona while
debugging:

```bash
gh workflow run lfa-agent-testers.yml -f agent=false -f personas=api24-root
```

## Set up once

Runners are free only for public repositories, and the logs of a public repo
are public. This repo is public on purpose.

```bash
./setup.sh
```

Run it in **your** terminal. It creates the results key pair (the private half
stays in `~/.mobile-agent-testers`), stores `ARTIFACT_PASSPHRASE`, and asks for
your Claude subscription token (`claude setup-token`) or Anthropic API key. It
then commits and pushes `results_public.pem`. Never paste a token into chat or
commit it.

Until `setup.sh` runs, the workflow detects the template's key and uploads the
reports as a plain artifact instead of pretending they are encrypted. After it
runs, results are encrypted with your key.

## Run

```bash
# install + LFA's own E2E checks, no model cost
gh workflow run lfa-agent-testers.yml -f agent=false

# the full run (start with 2-4 personas on a Claude subscription)
gh workflow run lfa-agent-testers.yml \
  -f lfa_ref=feat/bridge-layer -f agent=true -f model=sonnet
```

`lfa_ref` is any branch, tag or SHA of `pdev-labs/Linux-For-Android`. Use the
bridge branch while it is unreleased, then `alpha` or `main`.

Follow a run with `gh run watch`. Collect the artifacts with `gh run download
<id>`; when the results key is yours, `scripts/collect.sh` is available from the
template but the artifact already contains `results.enc/<persona>.tgz` or the
encrypted bundle.

## What the agent checks

- `lfa bridge status/doctor/flags/ps`, and the guest `/proc/self/cgroup`,
  `mounts`, `mountinfo`, `thread-self/*`, `/proc/self/root`, `/dev/shm`,
  `XDG_RUNTIME_DIR`, and hostname.
- root versus the Linux user account, through LFA and proot-distro.
- `start-linux` menu: desktop, root/user terminals, stop, manager menu, quit.
- Desktop start/stop for the persona's backend and cleanup of the bridge
  session.
- `lfa bridge off`/`on`, including the login profile hook.

The brief is `briefs/lfa.md`. Each job runs LFA's `tests/termux-e2e.sh` first,
so the agent starts from a known-installed instance; if those checks fail, the
agent investigates the failure instead of assuming the feature is absent.

## Honest limits

- Android only. LFA has no iOS target.
- This is exploratory testing on top of LFA's existing matrix, not a
  replacement for it. LFA's own CI covers more distros, desktops and scenarios.
- Android 24 uses the pinned legacy Termux; its results are not representative
  of newer releases.
- The agent reads command output and screenshots; it can misread a terminal.
  Read the evidence before trusting a finding.
- A Claude subscription can be used up quickly. 8 agents at once against a
  small plan is a bad idea; 2-4 is a sane first batch.
- FUSE, DRM render nodes, PID namespaces and raw DRM ioctls are still kernel
  limits, not bugs the agent can fix.
