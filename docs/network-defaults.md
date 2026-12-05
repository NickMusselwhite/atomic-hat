# Network defaults: firewall, Sunshine web UI, Podman socket

The image ships three network defaults. Each is only a default: anything you
change on the PC is stored in `/etc`, which wins over the image and is kept
across `bootc upgrade`.

| What | Default in the image | Files |
| --- | --- | --- |
| Firewall | Incoming connections refused, except Sunshine and Steam (plus mDNS and DHCPv6, explained below). Outgoing allowed. | [`zones/atomic-hat.xml`](../system_files/usr/lib/firewalld/zones/atomic-hat.xml), [`services/atomic-hat-sunshine.xml`](../system_files/usr/lib/firewalld/services/atomic-hat-sunshine.xml), [`network-defaults.sh`](../build_files/network-defaults.sh) |
| Sunshine web UI (port 47990) | Reachable only from the PC itself | The firewall zone simply doesn't open it |
| Root Podman API socket | Off | [`40-atomic-hat.preset`](../system_files/usr/lib/systemd/system-preset/40-atomic-hat.preset) |

[`validate-final.sh`](../build_files/validate-final.sh) fails the build if
the default zone, the list of allowed services, or the Sunshine ports differ
from what is written here.

## Firewall

### Why change Fedora's default

Fedora Kinoite's default zone, `FedoraWorkstation`, accepts incoming TCP and
UDP on every port from 1025 to 65535, plus SSH. Any program that starts
listening on one of those ports is reachable from the rest of the network
without you deciding so. The `atomic-hat` zone does the reverse, like
CachyOS's or Ubuntu's `ufw` default: refuse everything incoming, allow
everything outgoing, then open only what you use.

Replies to connections the PC makes itself (web pages, Steam downloads,
game servers, Moonlight on another device connecting out) are always
allowed. The zone only affects connections that other devices start.

### What is allowed in

| Service | Ports | Why |
| --- | --- | --- |
| `atomic-hat-sunshine` | TCP 47984, 47989, 48010; UDP 47998-48000 | Streaming to Moonlight. Not 47990, the web UI. Each port is explained in the service file. |
| `steam-streaming` | TCP 27036-27037; UDP 27031-27036, 10400-10401 | Steam Remote Play from this PC. Fedora's definition. |
| `steam-lan-transfer` | TCP 27040; UDP 27031-27036 | Copying installed games between PCs on the LAN. Fedora's definition. |
| `mdns` | UDP 5353 (multicast only) | Lets Moonlight find the PC by itself, and lets the PC find printers and `.local` names. Without it, add the PC in Moonlight by IP address. |
| `dhcpv6-client` | UDP 546 (link-local only) | Getting an IPv6 address on networks that use DHCPv6. Every Fedora zone has it. |

Ping and other ICMP messages are still answered, as in every firewalld zone.
Other incoming connections get a "rejected" reply rather than silence.

### Things that worked before and now need opening

These listened on ports that `FedoraWorkstation` left open:

- **KDE Connect** (phone integration): `kdeconnect` service.
- **SSH into this PC**, if you enabled `sshd`: `ssh` service.
- **Hosting a LAN game** or any other server (Minecraft LAN, a dev web server
  you open from your phone): its port, for example `25565/tcp`.
- **Sunshine's web UI from another device**: on purpose, see below.

Libvirt VMs are not affected: their network (`virbr0`) has its own `libvirt`
zone.

### How the change reaches an existing PC

The image replaces Fedora's `/etc/firewalld/firewalld.conf` (a symlink to
`firewalld-workstation.conf`) with a copy that says
`DefaultZone=atomic-hat`. On `bootc upgrade`, files in `/etc` that you never
changed are taken from the new image, so the new default arrives by itself.
If you did change that file (for example with `firewall-cmd
--set-default-zone`), your copy is kept and you'll need to switch yourself:
`sudo firewall-cmd --set-default-zone=atomic-hat`.

A network connection can also name its own zone in NetworkManager, which
beats the default. After the upgrade, check:

```bash
firewall-cmd --get-default-zone   # atomic-hat
firewall-cmd --get-active-zones   # your Ethernet/Wi-Fi should be under atomic-hat
sudo firewall-cmd --list-all      # what is allowed right now
```

If a connection is under another zone, clear its zone so it follows the
default: `nmcli connection modify "<name>" connection.zone ""`, then
reconnect.

### Changing it on the PC

`--permanent` writes to `/etc/firewalld/`, which upgrades keep. Run
`sudo firewall-cmd --reload` after each change to apply it.

```bash
# Allow a known service (list them with: firewall-cmd --get-services)
sudo firewall-cmd --permanent --zone=atomic-hat --add-service=kdeconnect
# Allow a single port
sudo firewall-cmd --permanent --zone=atomic-hat --add-port=25565/tcp
# Take something away
sudo firewall-cmd --permanent --zone=atomic-hat --remove-service=mdns
sudo firewall-cmd --reload
```

`firewall-config` (included in Kinoite) does the same with a GUI; pick
**Permanent** in its Configuration menu so changes are saved.

The first `--permanent` change copies the whole zone to
`/etc/firewalld/zones/atomic-hat.xml`. From then on that copy is used
instead of the image's, so later image changes to the zone won't reach you.
To go back to the image's version of the zone:

```bash
sudo firewall-cmd --permanent --load-zone-defaults=atomic-hat
sudo firewall-cmd --reload
```

To go back to Fedora's open default instead:
`sudo firewall-cmd --set-default-zone=FedoraWorkstation`.

## Sunshine web UI: this PC only

Sunshine's web UI on port 47990 is where you set its admin login, change
settings and enter Moonlight's pairing PIN. By default Sunshine accepts it
from the whole LAN, and the first person to open it creates the admin
login. The `atomic-hat-sunshine` firewall service opens the streaming ports
only, so the UI can be reached only from the PC itself:

- open `https://localhost:47990` in a browser **on the PC**;
- to pair, start pairing in Moonlight on the other device, then type the PIN
  it shows into that page on the PC.

Streaming itself doesn't use port 47990, so Moonlight works as before.

Sunshine has its own setting for this too, as a second lock: in the web UI,
**Configuration → Network → Origin Web UI Allowed → PC**. It is stored in
your home folder (`~/.config/sunshine/sunshine.conf`), so the image can't
set it for you, but it is worth setting once.

To open the web UI to the LAN anyway (not recommended):
`sudo firewall-cmd --permanent --zone=atomic-hat --add-port=47990/tcp`.

If you change Sunshine's port setting, every streaming port moves with it.
Copy the service file to `/etc/firewalld/services/atomic-hat-sunshine.xml`,
edit the numbers, and `sudo firewall-cmd --reload`.

## Podman API socket: off

`podman.socket` provides `/run/podman/podman.sock`, an API that lets any
program allowed to open the socket start root containers. It is mainly for
Docker-compatible tools. The template this image came from enabled it, and
nothing in the image uses it, so it is now off. Normal `podman` commands
and Distrobox don't need it. Your own rootless socket
(`systemctl --user enable podman.socket`) isn't affected.

The image no longer enables it, and
[`40-atomic-hat.preset`](../system_files/usr/lib/systemd/system-preset/40-atomic-hat.preset)
keeps a fresh install from turning it on at first boot. On an existing PC,
the upgrade removes the old "enabled" link in `/etc`, because it came from
the image and you didn't change it.

To turn it on for your PC (kept across upgrades):
`sudo systemctl enable --now podman.socket`. Check with
`systemctl is-enabled podman.socket`.
