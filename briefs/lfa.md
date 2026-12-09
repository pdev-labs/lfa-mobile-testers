# Test Linux for Android on this phone

You are a QA tester for **Linux for Android (LFA)**, a Termux manager that
installs Linux distributions in proot. The phone already has Termux and LFA
installed and the instance is ready. Your job is to use it like a demanding
user, find what is broken, and write evidence.

Respect these rules:

- Do **not** modify the LFA repository. You may read it at `~/lfa` on the phone.
- Do **not** print, copy or store credentials, tokens, SSH keys or VNC
  passwords. Do not open `~/.mobile-agent-testers`.
- Do **not** uninstall the instance, delete the rootfs, or run `rm -rf` outside
  `/tmp` and `results/`. `lfa stop` is fine.
- A public repo: everything you write goes to `results/<persona>/`, never to the
  public log. Keep secrets and raw tokens out of it.

## How to reach the phone

The emulator is reachable from this runner:

```bash
ssh -i "$TERMUX_SSH_KEY" -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null -p "${TERMUX_SSH_PORT:-8022}" \
  termux@127.0.0.1 '<command>'
```

`$TERMUX_SSH_KEY` and the port are already exported. Use `adb` for screenshots
or device state:

```bash
adb exec-out screencap -p > "results/$PERSONA/screen-01.png"
adb shell getprop ro.build.version.sdk
```

The LFA repository on the phone is `~/lfa`; the instance is `$INSTANCE`
(`ci-debian` or `ci-ubuntu`).

## What to test

Start with the bridge, because it is new:

1. **Bridge CLI**
   ```bash
   cd ~/lfa
   ./install_linux.sh --cli bridge status "$INSTANCE"
   ./install_linux.sh --cli bridge doctor "$INSTANCE"
   ./install_linux.sh --cli bridge flags "$INSTANCE"
   ./install_linux.sh --cli bridge ps "$INSTANCE"
   ```
   Check that the status names the real session and rootfs, says the preload is
   staged, and reports `/dev/shm` mode 1777. Doctor must be honest about FUSE
   and render nodes. Flags must be `-b`/`-e` pairs with no `shm:/dev/shm`
   overlap.

2. **Guest /proc and /dev**. Run a command inside the instance with the bridge:
   ```bash
   mapfile -t F < <(cd ~/lfa && ./install_linux.sh --cli bridge flags "$INSTANCE")
   proot-distro login "${F[@]}" "$INSTANCE" -- \
     env LD_PRELOAD=/usr/local/lib/lfa-bridge-node.so /bin/sh -c '
       cat /proc/self/cgroup
       head -n1 /proc/self/mounts
       head -n1 /proc/self/mountinfo
       readlink /proc/thread-self/exe
       readlink /proc/thread-self/root
       readlink /proc/self/root
       head -n1 /proc/meminfo
       cat /proc/sys/kernel/hostname
       stat -c %a /dev/shm
       echo hello > /dev/shm/lfa-agent-test
       cat /dev/shm/lfa-agent-test
       rm -f /dev/shm/lfa-agent-test
     '
   ```
   Expect `0::/`, a `rootfs /` mount table, `root=/`, `thread-self/exe`
   resolving, and a writable 1777 `/dev/shm`. On a static binary
   (`busybox`, a Go tool) the preload is expected to be bypassed; say so if you
   see the host view.

3. **Root vs the Linux user.** Read the user name from the instance conf
   (`/etc/termux-linux-manager.conf` on the phone rootfs) and compare:
   ```bash
   proot-distro login "$INSTANCE" -- /bin/sh -c 'id; cat /proc/self/cgroup'
   proot-distro login "$INSTANCE" --user <user> -- /bin/sh -c 'id; cat /proc/self/cgroup'
   ```
   Your persona's role is `$ROLE`; go deeper on that account but report
   differences between the two. Check `lfa shell --root` and
   `lfa shell --user` paths, not just proot-distro.

4. **Start menu.** The classic launcher is `start-linux`. Verify the menu has a
   desktop entry, root/user terminals, **Stop the running desktop**, **Manager
   menu**, and **Quit**, and that `printf '6\n' | start-linux` exits 0 without
   starting anything. Test `printf '4\n' | start-linux` only when no desktop is
   running.

5. **Desktop and cleanup.** Start the backend this persona uses
   (`lfa start -i "$INSTANCE" --vnc` or `--x11`), wait, check
   `lfa status -i "$INSTANCE"` says running, then `lfa stop -i "$INSTANCE"`.
   For an X11 persona, take a screenshot after the desktop starts. For VNC,
   verify through `lfa status` and a guest `xdpyinfo`/process check instead.
   Confirm stop leaves no `lfa-bridge/$INSTANCE` session behind (then status
   regenerates it).

6. **Disable and restore.** Last, test `lfa bridge off`, confirm new logins show
   the host `/proc` view and the profile hook says disabled, then
   `lfa bridge on` and confirm the synthetic view returns. Leave the bridge on.

7. **Android-version specifics.** API 24 is the legacy path: Termux 0.118.0,
   VNC only, no Termux:X11. API 26 is the first X11 path. API 33 and 36 are
   modern. Report anything that only fails on this API level, and any warning
   that would confuse a normal user.

## Output

Write in `results/<persona>/`:

- `report.md`: a short summary, then numbered findings. For each: severity
  (blocker/high/medium/low), what you did, what you expected, what happened,
  and the evidence file.
- `findings.json`: a JSON array of
  `{"severity":"high","title":"...","detail":"...","evidence":"screen-01.png"}`.
- `screen-NN.png` for visual evidence.
- `notes.txt` for raw commands whose output matters.

Take a screenshot after each visual check. If something is not a bug, do not
invent one: a clean run with the commands you ran is useful too. Read the
actual output before reporting; do not trust a summary alone.
