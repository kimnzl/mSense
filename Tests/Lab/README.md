# Local OPNsense Docker lab

mSense targets API families starting with 25.1. The recommended release is 26.1. These are the assumptions in `Sources/Harbor/Connection.swift`. A working login on a release does not establish full feature support.

| DVD | Local HTTPS port | What to check |
| --- | --- | --- |
| 25.1 | 18541 | CamelCase API routes, timed rollback |
| 25.7 | 18547 | snake_case routes, timed rollback |
| 26.1.6 | 18641 | Unified Kea leases, timed rollback, individual DNS blocklists and port forwards |
| 26.7 | 18443 | Immediate apply confirmation. Timed rollback and Keep changes are unavailable. |

## Run a lab

Docker Compose runs QEMU inside a container. Each lab boots three VMs from one Compose project, with OPNsense between a LAN client and a simulated WAN. The first image build needs network access to download Alpine packages. The guest WAN stays isolated.

On the Mac, start Docker Desktop with Compose and install `qemu-img` (included in Homebrew’s `qemu` package). Console screenshots need Python 3 with Pillow. The authenticated tests also need the Swift toolchain used to build mSense.

### Choose installer media

Download an **amd64 DVD** for each release you want to test. Keep the original filenames, such as `OPNsense-26.7-dvd-amd64.iso` or `OPNsense-26.7-dvd-amd64.iso.bz2`. The importer requires Python 3.8 or later.

Start at the repository root. Replace `~/Media/nix/OPNsense` with the folder containing your DVDs.

```sh
cd Tests/Lab
./scripts/import-isos.py ~/Media/nix/OPNsense
```

The importer checks the top level of the folder for each release in [versions](versions). When both formats exist, it prefers the ISO. It leaves the source files untouched.

| Available media | Your choice | What the lab uses |
| --- | --- | --- |
| ISO | **Yes** or `--in-place` | The original file, mounted read-only. No extra copy is needed. |
| ISO | **No** or `--copy` | A verified local copy at `lab/<version>/installer.iso`. |
| Compressed DVD only | No prompt, either mode | A verified ISO extracted to `lab/<version>/installer.iso`. |

For unattended runs, choose one of these commands from `Tests/Lab/`. The first configures all available releases. The second keeps a local copy of just one release.

```sh
./scripts/import-isos.py --in-place ~/Media/nix/OPNsense
./scripts/import-isos.py --copy --version 26.7 ~/Media/nix/OPNsense
```

### Move or replace a DVD

In-place mode saves one absolute path per release in a Git-ignored file. For example, run `cat lab/26.7.iso-path` from `Tests/Lab/` to see the DVD selected for 26.7. Use `lab.sh` to start the guest so Docker Compose receives that path. Docker Desktop needs read access to the folder.

If the DVD moves, stop the guest and point the importer at the new directory. For example, to use a DVD on an external drive, run these commands from `Tests/Lab/`.

```sh
./scripts/import-isos.py --in-place --version 26.7 "/Volumes/Lab Media/OPNsense"
./lab.sh 26.7 start
```

Use `--copy` instead if the drive may be disconnected. A successful local import clears the saved external path and reuses any valid local ISO. Switching back to in-place mode leaves an existing local copy on disk. Changing media does not replace the guest disk, `lab/<version>/system.qcow2`.

### Verify installer checksums

Before extraction, the importer checks the archive against the SHA-256 digest in [versions](versions) from the [OPNsense release notes](https://github.com/opnsense/changelog/tree/master/community). It checks the uncompressed ISO against [iso.sha256](iso.sha256). The launcher repeats the ISO check before each start.

If verification fails, check the release and filename. To retry from a known-good archive when a damaged ISO is also present, select the archive explicitly.

```sh
./scripts/import-isos.py --version 26.7 ~/Media/nix/OPNsense/OPNsense-26.7-dvd-amd64.iso.bz2
```

When adding a release, record its version, local HTTPS port and published archive digest in `versions`. Verify the archive before decompressing it, then record the version and SHA-256 digest of the extracted DVD in `iso.sha256`.

### Start a guest

From `Tests/Lab/`, initialize and start a guest. Omitting the version selects 26.7.

```sh
docker compose version
qemu-img --version
./lab.sh 26.7 init
./lab.sh 26.7 start
./lab.sh 26.7 screen
open lab/26.7/console.png
```

Wait for the guest login prompt. Repeat the last two commands to refresh the screenshot. If prompted to assign interfaces, use the LAN adapter ending in `01:01:01` for 192.168.1.1/24 and the WAN adapter ending in `02:02:02` for DHCP. Then check the baseline from `Tests/Lab/`.

```sh
./lab.sh 26.7 status
./lab.sh 26.7 smoke
```

A passing smoke test reports the login page, a successful LAN connection to the WAN server and a timeout for unsolicited WAN traffic. If the login page appears before routing is ready, allow the guest to finish booting and run the smoke test again. Leave it running for the tests below.

Init reuses configured media and creates a sparse 8 GiB disk in `lab/<version>/` if needed. Without media it searches `~/Downloads`. You can also pass a directory or DVD file directly to `./lab.sh 26.7 init`. Boot uses the disk first, then the DVD. The first boot of an empty disk runs a disposable live session. Allow several minutes for x86 emulation. Run one release at a time on memory-constrained systems.

Open https://127.0.0.1:18443/ for 26.7 or substitute the release's port. Compare the self-signed certificate fingerprint with the VM console. The status and smoke commands skip certificate verification for the unauthenticated login page check. Keep production backups and credentials out of the lab. Create a separate API user and key inside the VM for app tests.

For a persistent install, follow the [installer instructions](https://docs.opnsense.org/manual/install.html). Use `./lab.sh screen` to capture the current display and `./lab.sh key down ret` to send individual QEMU keys. Use `./lab.sh type` at a console input prompt to enter a line of lowercase letters and digits. Input is hidden on the Mac. Check the VM prompt first, as the VM can echo typed text. Select UFS and only the blank vtbd0 disk. Set a unique root password. Stop sends an ACPI shutdown request and waits for the guest. Snapshot creates a named offline checkpoint of the disk. Live DVD settings disappear on reboot.

## Test traffic

Docker runs QEMU without privileged mode. Each firewall defaults to 2 GiB of RAM. Start a stopped guest with `FIREWALL_MB=1024 ./lab.sh 26.7 start` for 1 GiB. The two Linux clients each use another 192 MiB, plus emulation overhead. Both guest sizes are below the [official 3 GB RAM minimum](https://docs.opnsense.org/manual/virtuals.html). The same guide recommends at least 8 GB of disk. Treat service failures under memory pressure as possible lab limitations.

The Linux guests sit on separate virtual Ethernet segments. Each client has a direct virtual link to the firewall. The LAN client has a second, restricted management link. The WAN has no route to the physical LAN or internet. Only management HTTPS is published on Mac loopback. Other users of the Mac can reach that port.

Run `./lab.sh smoke` after the console reaches the login prompt. HTTPS may respond before routing starts. This check expects the factory policy, including a timeout for unsolicited WAN traffic. Each individual probe returns success only when it receives the expected HTTP response.

| Direction | Command | Expected response |
| --- | --- | --- |
| LAN to WAN | `./lab.sh outbound` | `msense-wan` from 198.18.0.20 port 8080 through the default LAN policy and outbound NAT |
| WAN to LAN | `./lab.sh inbound` | Blocked by default. Expect `msense-lan` only with an appropriate forward and filter rule. |

The WAN client provides DHCP at 10.0.2.2 and hosts a simulated remote destination on 198.18.0.20. It contacts the firewall DHCP address 10.0.2.15 on TCP port 18080. For a positive test on this isolated VM, account for private-address blocking on WAN, restrict the source to 10.0.2.2, and forward to 192.168.1.20 port 8080. Check the filter log and repeat after disabling the forward. A failed probe alone cannot distinguish a firewall drop from a client or routing failure.

To investigate HTTP 500, compare the same harmless rule rename with and without `System: Deny config write` on a dedicated test user. Record the version, the failing step from Change History and the firewall log. Check pending changes before a retry.

## Finish a run

After an interrupted run, inspect pending settings and leftover test records before reusing the guest. Revoke temporary API keys in the guest and delete the corresponding local credential files. Run the smoke test again with the factory policy restored. From `Tests/Lab/`, shut down the guest before taking an optional disk snapshot.

```sh
./lab.sh 26.7 smoke
./lab.sh 26.7 stop
./lab.sh 26.7 snapshot
```

Snapshots capture the installed disk only. Live DVD settings disappear at shutdown, and the certificate and API credentials can change on the next boot.
