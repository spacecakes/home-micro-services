# Scripts

## Tailscale on Synology (`ts.sh`)

`ts.sh` keeps the Tailscale package on a Synology NAS running, updated and
with a valid HTTPS certificate. One subcommand per Task Scheduler task:

| Subcommand | What it does |
| --- | --- |
| `watchdog` | Restarts the package when tailscaled is down or stuck. Runs `configure-host` and restarts when tailscaled runs without a TUN device. |
| `update` | Installs the upstream Tailscale release one day after it appears. Mails when it has updated. |
| `cert` | Renews the Tailscale HTTPS certificate and installs it in DSM. Mails when all attempts fail. |

Why the watchdog exists: the DSM package unit has no restart policy, so a
crashed tailscaled stays down. DSM also starts the package at boot before
`/dev/net/tun` exists, and udev resets that device to root-only when the tun
module loads. Both leave tailscaled in userspace mode: inbound connections
work, but the NAS cannot reach the tailnet itself (Hyper Backup, Drive).

`cert` is safe to run monthly. Tailscale returns the cached certificate until
two thirds of its 90-day lifetime have passed, so a real renewal happens once
per quarter.

### Prerequisites

1. Install the **Git** package from Package Center.
2. Clone this repository to `/volume1/docker` as root:

   ```sh
   sudo git clone https://github.com/spacecakes/home-micro-services.git /volume1/docker
   ```

   Use the same path on every NAS so the task definitions are identical.
   After a change to `ts.sh`, run `git pull` in that directory on each NAS.
3. Set up email in **Control Panel > Notification > Email**. `ts.sh` sends
   mail to the recipients configured there. Without it, mail is skipped and a
   line is written to Log Center instead.

### Tasks

Create these in **Control Panel > Task Scheduler**. All run as user `root`.

| Task name | Create > | Schedule | User-defined script |
| --- | --- | --- | --- |
| Tailscale watchdog (boot) | Triggered Task > User-defined script | Event: **Boot-up** | `/volume1/docker/scripts/ts.sh watchdog` |
| Tailscale watchdog | Scheduled Task > User-defined script | Daily, repeat **every 5 minutes** | `/volume1/docker/scripts/ts.sh watchdog` |
| Tailscale update | Scheduled Task > User-defined script | Daily at 00:00 | `/volume1/docker/scripts/ts.sh update` |
| Tailscale cert | Scheduled Task > User-defined script | Monthly | `/volume1/docker/scripts/ts.sh cert` |

Steps for each task:

1. **General**: enter the task name, set **User** to `root`, keep **Enabled**
   checked.
2. **Schedule**: set the trigger from the table. For the 5-minute watchdog,
   choose *Run on the following days: Daily* and *Frequency: Every 5 minutes*.
3. **Task Settings**: paste the command into **User-defined script**. Leave
   **Send run details by email** off; `ts.sh` mails on its own.

Keep **Task Scheduler > Settings > Save output results** on. On DSM 7.3 it
stores the output of triggered tasks only, so the boot-up watchdog leaves one
folder per boot under the output share and the 5-minute task leaves none.

The boot-up task replaces any older "configure host" boot task. Delete that
one.

### Checking

- **Log Center > Logs > System**, filter on `ts`, lists every restart,
  skipped mail and failed renewal.
- **Task Scheduler > View Result** on the boot-up task shows what the watchdog
  did at the last boot.
- `tailscale status --json | grep -E '"(BackendState|TUN)"'` as root must show
  `Running` and `true`.

### Manual run

```sh
sudo /volume1/docker/scripts/ts.sh watchdog
```

Set `update_args="--dry-run"` at the top of `ts.sh` to test `update` without
installing anything.

## DHCP watchdog on Synology (`dhcp-watchdog.sh`)

Restarts DSM's DHCP client when the NAS has link but only a 169.254.x.x
address.

Why it exists: when the router does not answer DHCP, for example while it
reboots after a nightly UniFi firmware update, DSM's patched dhclient falls
back to a link-local address and never gets a lease again by itself. DSM
restarts dhclient on link up, so the NAS recovers only if the fallback happens
while the link is down. If it happens after the link is back, the NAS stays
offline until someone reboots it. The NAS logs show both outcomes on the same
night on two units (one back in 20 seconds, the other offline for 17 hours),
and every recovery without a reboot came right after a dhclient restart.

Before each restart the script writes the network and dhclient state to
`/var/log/dhcp-watchdog/` (newest 20 kept) and logs the outcome to Log
Center, so the next incident shows whether dhclient was stuck, dead or never
heard back from the router.

| Task name | Create > | Schedule | User-defined script |
| --- | --- | --- | --- |
| DHCP watchdog | Scheduled Task > User-defined script | Daily, repeating (e.g. every 30 minutes) | `/volume1/docker/scripts/dhcp-watchdog.sh [iface]` |

It expects the repository at `/volume1/docker` like `ts.sh`. `iface` is the
LAN interface and defaults to `eth0`. With Virtual Machine Manager installed,
DSM moves the address to an Open vSwitch bridge, so pass `ovs_ethN` instead
(the interface that holds the address in `ip -4 addr`).

### Checking

- **Log Center > Logs > System**, filter on `dhcp-watchdog`, lists every
  restart and whether the NAS got a lease.
- `ls /var/log/dhcp-watchdog/` lists the state dumps.

```sh
sudo DRY_RUN=1 /volume1/docker/scripts/dhcp-watchdog.sh   # write a state dump, restart nothing
```

## Quieter fans (`silence-fans.sh`)

Rewrites DSM's **Quiet mode** fan curve (`DUAL_MODE_LOW` in
`/usr/syno/etc.defaults/scemd.xml`) with the values at the top of the script,
then restarts `scemd`. **Cool mode** keeps Synology's curve, so you can switch
between the two in **Control Panel > Hardware & Power**. The script sets
absolute values, so running it again changes nothing. Each sensor's top step
must stay at 255, so the fans can still reach full speed before DSM's
overheat shutdown.

| Task name | Create > | Schedule | User-defined script |
| --- | --- | --- | --- |
| Silence fans | Triggered Task > User-defined script | Event: **Boot-up** | `/volume1/docker/scripts/silence-fans.sh` |

DSM updates restore the stock file, and the boot-up task applies the curve
again.

```sh
DRY_RUN=1 /volume1/docker/scripts/silence-fans.sh   # show the diff, no root needed
sudo /volume1/docker/scripts/silence-fans.sh        # apply
```

## Start failed containers (`start-failed-containers.sh`)

Starts each container on the Docker LXC whose last start failed. A systemd
timer runs it every minute.

Why it exists: Docker restarts a container that exits, but not one that never
started. At boot, a container with an NFS volume fails to start when the LXC
has no DHCP lease yet or the NAS is still booting, and it stays down. Docker
records an error (`State.Error`) only when a start fails, never on a manual
stop, so the script never starts a container that you stopped yourself.

### Install

On the Docker LXC, as root:

```sh
systemctl link /srv/docker/scripts/systemd/start-failed-containers.service
systemctl enable --now /srv/docker/scripts/systemd/start-failed-containers.timer
```

### Checking

- `journalctl -t start-failed-containers` lists each start and each failed
  attempt with its error.
- `systemctl list-timers start-failed-containers.timer` shows the next run.
