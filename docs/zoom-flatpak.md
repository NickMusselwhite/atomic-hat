# Zoom: Flathub's Flatpak, guarded

Zoom is installed as the Flathub Flatpak `us.zoom.Zoom`, not as Zoom's RPM.
A small service on the PC installs it and keeps it up to date, and refuses
any release that would download Zoom from anywhere other than Zoom's own
server, `cdn.zoom.us`.

| File | What it does |
| --- | --- |
| [`zoom-flatpak-guard.sh`](../system_files/usr/libexec/atomic-hat/zoom-flatpak-guard.sh) | Checks and installs or updates Zoom (runs as root) |
| [`atomic-hat-zoom-guard.service`](../system_files/usr/lib/systemd/system/atomic-hat-zoom-guard.service), [`.timer`](../system_files/usr/lib/systemd/system/atomic-hat-zoom-guard.timer) | Run the guard 5 minutes after boot, then daily |
| [`zoom-flatpak-guard-notify.sh`](../system_files/usr/libexec/atomic-hat/zoom-flatpak-guard-notify.sh) | Desktop warning when Zoom was held back (runs as you) |
| [`atomic-hat-zoom-guard-notify.service`](../system_files/usr/lib/systemd/user/atomic-hat-zoom-guard-notify.service), [`.path`](../system_files/usr/lib/systemd/user/atomic-hat-zoom-guard-notify.path) | Run the warning at login and whenever the guard's status changes |
| [`ci/check-zoom-flathub.sh`](../ci/check-zoom-flathub.sh), [`zoom-flathub.yml`](../.github/workflows/zoom-flathub.yml) | Daily early warning in GitHub Actions |
| [`ci/test-zoom-guard.sh`](../ci/test-zoom-guard.sh) | Tests the guard's URL checks |

## Why a Flatpak, and why a guard

The old build downloaded Zoom's RPM from a "latest" URL and checked it with
Zoom's signing key. That RPM then ran outside any sandbox. The Flatpak runs
Zoom in a sandbox with a fixed list of permissions, which is the main gain.

Flathub's Zoom package is made by volunteers, not by Zoom. It does not contain
Zoom: it holds a recipe, a small start-up script, and the address, size and
sha256 of Zoom's own tarball. Flatpak downloads that tarball when it installs
or updates the package, checks the sha256, and unpacks it. Flathub signs the
package, so nobody can change the address on the way to your PC. The risk is a
new release in which the address itself changes: if a maintainer's account
were taken over, the next release could download "Zoom" from anywhere, with a
matching sha256. That is what the guard prevents.

## What the guard does

Each run (see the comments in the script for the exact commands):

1. Keeps Zoom **masked** in the system Flatpak installation. A masked app is
   skipped by `flatpak update` and by KDE Discover, even when you name it, so
   the guard is the only thing that updates Zoom.
2. Checks that the `flathub` remote points at `https://dl.flathub.org/repo/`,
   and that Zoom (if installed) came from it.
3. Looks up Flathub's newest Zoom release and reads that exact release's
   signed metadata.
4. Requires every download URL in it to match
   `^https://cdn\.zoom\.us/prod/<version>/zoom_x86_64\.tar\.xz$`: HTTPS,
   exactly the host `cdn.zoom.us`, no port, no user name, no query.
5. Installs it (the first time) or updates to that same release, then masks
   Zoom again.
6. Reads the URL list Flatpak really used for the installed release. If it is
   not Zoom's, uninstalls Zoom and refuses that release from then on.

If step 4 or 6 fails, Zoom stays on the version it has (or is not installed),
and you get a desktop notification, **"Zoom update held back"**. It repeats at
each login and each day until Flathub publishes a release the guard accepts.
You also get a quieter notification if the guard has not completed a check for
3 days (for example, no network), because Zoom may then be out of date.

If you uninstall Zoom yourself, the guard does not install it again. To get it
back: `sudo rm /var/lib/atomic-hat/zoom-guard/installed-once`, then
`sudo systemctl start atomic-hat-zoom-guard.service`.

### Checking it by hand

```bash
systemctl list-timers atomic-hat-zoom-guard.timer   # when it runs next
sudo systemctl start atomic-hat-zoom-guard.service  # run it now
journalctl -u atomic-hat-zoom-guard                 # what it did, and every URL it saw
cat /var/lib/atomic-hat/zoom-guard/status           # state=ok | held | error
flatpak mask --system                               # should list us.zoom.Zoom
```

### Where it can be bypassed

- **Root.** Anyone with `sudo` can run `flatpak mask --remove us.zoom.Zoom`
  and update freely. The guard masks it again on its next run.
- **A per-user install.** `flatpak install --user us.zoom.Zoom` creates a
  separate copy in your home folder that the guard does not manage. Keep to
  the system copy.
- **The first install, in a narrow window.** `flatpak install` cannot be told
  which release to install, so if Flathub publishes a release in the seconds
  between steps 3 and 5, that one is installed. Step 6 then checks it.
- **Updates also have a short window** while Zoom is unmasked (step 5). Discover
  or `flatpak update` running at that moment would install the same release
  the guard just checked, unless Flathub published another in those seconds.
  Step 6 catches that too.
- **Flathub itself.** The guard trusts Flathub's signature, so it cannot
  defend against an attacker who controls Flathub's signing key; such an
  attacker could also change anything else in the package.
- **The rest of the package.** The guard checks where Zoom is downloaded from.
  The small start-up script and libraries that Flathub builds into the package
  are not checked by it. The daily GitHub check below warns about permission
  changes; read the change on GitHub before accepting it.

## Why not Flatpak's own "preinstall"?

Recent flatpak releases (1.17 and later) can preinstall apps listed in
`/usr/share/flatpak/preinstall.d/`. That would install Zoom without any of the
checks above, so the guard does the installing instead. Flatpaks live in
`/var`, which an image does not ship, so Zoom cannot be installed at build time
either way.

## The daily GitHub check

[`zoom-flathub.yml`](../.github/workflows/zoom-flathub.yml) runs
[`ci/check-zoom-flathub.sh`](../ci/check-zoom-flathub.sh) every day. It reads
Flathub's recipe for Zoom ([`us.zoom.Zoom.json`](https://github.com/flathub/us.zoom.Zoom))
and fails if:

1. a download is not an official Zoom URL (the same test the PC uses);
2. Flathub's update bot no longer follows `https://zoom.us/client/latest/zoom_x86_64.tar.xz`; or
3. Zoom's sandbox permissions differ from the list pinned in the script.

GitHub emails you when it fails. It is an early warning, not the protection:
the recipe can differ from what Flathub actually publishes, which is what the
PC checks. GitHub pauses scheduled workflows in a repository with no commits
for 60 days; re-enable it on the Actions tab if that happens.

### When the Flathub check fails

- **URL or update source:** look at the latest commits on
  [flathub/us.zoom.Zoom](https://github.com/flathub/us.zoom.Zoom/commits/master).
  If Zoom really moved its downloads (check zoom.us's own Linux download
  page), change `OFFICIAL_URL_RE` in the guard and the expected URL in the
  check, in one reviewed commit. Until then, the PC will hold Zoom back.
- **Permissions:** read the change. If it is acceptable, update
  `expected_finish_args` in the check. The PC does not hold Zoom back for
  this (Flatpak applies new permissions on update), so if you do not accept
  it, take the permission away with an override (next section).

## Zoom's permissions, and Wayland only

Flathub gives Zoom: network, sound (PulseAudio), **all devices**
(`--device=all`, for the webcam; Flatpak has no narrower camera permission),
both X11 and Wayland, a `~/Documents/Zoom` folder, and a few D-Bus names.

**X11 is not removed by default**, because doing so would most likely stop
Zoom from starting on this PC:

- Zoom uses XWayland unless `xwayland=false` is set in its own configuration
  file, and does not start without X11 otherwise
  ([flathub/us.zoom.Zoom#516](https://github.com/flathub/us.zoom.Zoom/issues/516)).
- With native Wayland, the Flatpak fails to start on some NVIDIA systems
  ([#602](https://github.com/flathub/us.zoom.Zoom/issues/602), open since
  November 2026).
- Wayland screen sharing (through the desktop portal and PipeWire) has a long
  list of open reports, on KDE too
  ([#355](https://github.com/flathub/us.zoom.Zoom/issues/355),
  [#412](https://github.com/flathub/us.zoom.Zoom/issues/412)).

To try Wayland only, which stops Zoom from reading other X11 windows and
keystrokes:

```bash
sudo flatpak override --system --nosocket=x11 us.zoom.Zoom
```

and set `xwayland=false` under `[General]` in Zoom's `zoomus.conf` (issue
#516 above discusses where the Flatpak reads it from). Then check that Zoom starts,
joins a meeting, and shares both a window and the whole screen. To undo it:

```bash
sudo flatpak override --system --reset us.zoom.Zoom
```

If it works well, it can be made the image default in a later change.

## Moving from the Zoom RPM

On the first boot of this image, the RPM is gone and the guard installs the
Flatpak within about 5 minutes (it needs the network; the download is about
300 MB). Zoom's settings and sign-in from the RPM (`~/.zoom`) are not carried
over: sign in again. If you had already installed Zoom from Flathub yourself,
system-wide, the guard takes it over and masks it.
