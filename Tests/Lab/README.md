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

## Authenticated tests

Run only against disposable lab configurations. The tests use the app’s API client and restrict connections to the loopback ports above. Each guest needs its own test key, firmware match and certificate pin.

1. In the guest web interface, follow the [API account setup](../../README.md#connect-your-firewall). Grant the test account the privileges for the selected cases, including firmware information. Use a write-capable lab account for mutations.
2. From the mSense repository root, run `mkdir -p -m 700 Tests/Lab/.secrets`. Create `Tests/Lab/.secrets/26.7.json` in a local editor using the template below. Set its permissions with `chmod 600 Tests/Lab/.secrets/26.7.json`. Substitute the DVD version for other guests.
3. Copy the key and secret from the guest’s downloaded key file. Set `pin` to the verified SHA-256 fingerprint of that guest’s HTTPS certificate, formatted as 32 uppercase hexadecimal byte pairs separated by colons. Keep these values out of shell history, logs and commits.

```json
{"key":"LAB_API_KEY","secret":"LAB_API_SECRET","pin":"UPPERCASE_COLON_SEPARATED_SHA256_FINGERPRINT"}
```

### Inspect editor forms

The Python 3 scripts use only the standard library. From the repository root, download default editor forms from a running lab guest using the credentials above. The downloader checks the certificate pin before sending credentials and accepts only the six read-only form names shown by `--help`.

```sh
Tests/Lab/scripts/api.py 26.1.6 rule forward
Tests/Lab/scripts/api.py 26.7 rule forward
Tests/Lab/scripts/fields.py 26.1.6 26.7 --form forward
```

Raw JSON stays in the ignored `Tests/Lab/lab/<version>/` directory. A successful download replaces the matching snapshot. The comparison runs offline and prints tab-separated defaults and selected options. Omit `--form` to compare all available forms. A missing snapshot is shown as `(no form)`, while `(absent)` means an individual field is missing from a saved form.

### Run the Swift tests

Start with one guest. Run these commands from the repository root. Without `MSENSE_LAB`, Swift skips the lab suite. Without `MSENSE_CASES`, it checks authenticated reads and available edit forms.

```sh
MSENSE_LAB=26.7 swift test --filter LabTests
```

**The next commands write and apply configuration.** Use a clean lab because a reload can apply other pending edits. Do not run two write suites on the same appliance at once. Start with a single case to isolate a failure. For example, validate the port forward before running the broader suite.

```sh
MSENSE_LAB=26.7 MSENSE_CASES=forward swift test --filter LabTests
MSENSE_LAB=26.7 MSENSE_CASES=rule,alias,host,blocklist,forward,outbound,vpn swift test --filter LabTests
MSENSE_LAB=25.1,25.7,26.1.6 MSENSE_CASES=rule,timer,keep swift test --filter LabTests
```

Comma-separated releases run in parallel. Start and provision every selected guest first, or substitute a single release. Check the `LAB` lines for the authenticated version, each action and the traffic results. A skipped API does not count as a successful write.

| Case | What to look for |
| --- | --- |
| `rule` | LAN traffic succeeds before the block, stops when enabled and resumes when disabled or deleted. |
| `forward` | WAN requests time out before creation, reach `msense-lan` when enabled and time out again after disabling or deleting. |
| `rule,timer` | The block expires on the firewall. The saved rule disappears and LAN traffic resumes. |
| `keep` | A confirmed disabled rule remains after the rollback deadline, then the suite removes it. |
| `alias,host,blocklist,outbound` | The app creates, edits, toggles and deletes test records and checks saved values. |
| `vpn` | The app creates a disabled WireGuard tunnel and peer, verifies their edits and removes them. |

Use `timer` and `keep` only on the three releases with rollback support. The suite skips `forward` and `blocklist` writes on the two 25.x releases. For a manual check, connect mSense to the guest’s loopback URL, repeat the change on a disposable record and compare **Change History → Details**, the guest’s saved configuration and a fresh traffic probe.

### Why 26.7 has no timed rollback

OPNsense [removed savepoints and rollback actions in #10411](https://github.com/opnsense/core/pull/10411), including the scripts that scheduled and cancelled the firewall-side timer. [#10440 restored Apply](https://github.com/opnsense/core/pull/10440) without a rollback revision. **Keep changes** previously called `cancelRollback` to cancel a pending restore. Granting additional API privileges cannot bring these actions back.

On 26.7, use `MSENSE_LAB=26.7 MSENSE_CASES=rule swift test --filter LabTests` to validate immediate changes and traffic. The suite rejects `timer` and `keep` for this release. In mSense, verify that review requires confirmation for immediate apply and offers no **Keep changes** countdown. A timer on the Mac could not reliably undo a rule that blocks the Mac’s connection to the firewall.

## Finish a run

After an interrupted run, inspect pending settings and leftover test records before reusing the guest. Revoke temporary API keys in the guest and delete the corresponding local credential files. Run the smoke test again with the factory policy restored. From `Tests/Lab/`, shut down the guest before taking an optional disk snapshot.

```sh
./lab.sh 26.7 smoke
./lab.sh 26.7 stop
./lab.sh 26.7 snapshot
```

Snapshots capture the installed disk only. Live DVD settings disappear at shutdown, and the certificate and API credentials can change on the next boot.

## Check the OPNsense API source

The upstream OPNsense API source is in [https://github.com/opnsense/core.git](https://github.com/opnsense/core.git). Use the release tag matching the DVD when investigating a difference. The source checks run without Docker or API credentials.

From the mSense repository root, clone the repository once if the sibling checkout does not already exist. For an existing checkout, skip the clone and fetch tags if any are missing.

```sh
git clone https://github.com/opnsense/core.git ../opnsense-core
git -C ../opnsense-core fetch --tags
python3 Tests/Lab/check-tags.py
```

For another checkout location, run `python3 Tests/Lab/check-tags.py /path/to/opnsense-core`. The script reads the tags in [versions](versions) without switching branches. Expect one match per release. It checks rollback actions, D-NAT fields and toggle semantics, individual DNS blocklist support and the read-only privilege. Confirm runtime behavior separately with the guest tests.

For example, compare the filter controller across releases and inspect how the 26.7 model stores port-forward fields.

```sh
git -C ../opnsense-core diff 26.1.6 26.7 -- src/opnsense/mvc/app/controllers/OPNsense/Firewall/Api/FilterBaseController.php
git -C ../opnsense-core show 26.7:src/opnsense/mvc/app/models/OPNsense/Firewall/DNat.xml
```

## Results from the December 2026 lab

All four guests ran with 2 GiB each. The 25.1, 25.7 and 26.1.6 guests used live DVDs. The last reported firmware 26.1.6_2. The 26.7 guest used the 8 GiB UFS install.

| Check | 25.1 | 25.7 | 26.1.6 | 26.7 |
| --- | --- | --- | --- | --- |
| Authenticated section reads and available edit forms | Passed | Passed | Passed | Passed |
| Block, rename, disable, re-enable, delete with LAN probes | Passed | Passed | Passed | Passed with floating rule |
| Alias and DNS host override writes and readback | Passed | Passed | Passed | Passed |
| Keep preserved the rule beyond the deadline | Passed | Passed | Passed | API removed |
| Timed rollback restored LAN traffic | Passed | Passed | Passed | API removed |
| Restricted WAN forward with traffic probes | API absent | API absent | Passed | Passed |
| Individual DNS blocklist writes | API absent | API absent | Passed | Passed |
| Outbound mapping writes and readback | Passed | Passed | Passed | Passed |
| Disabled WireGuard tunnel and peer changes | Passed | Passed | Passed | Passed |

Some alias and Unbound reloads exceeded the original ten-second request timeout. The affected writes passed with a longer wait. One 25.1 firmware read timed out with the guests running in parallel and passed in isolation.

The 25.x guests returned 404 for D-NAT and an empty HTTP 200 for individual blocklists. On 26.x the WAN client reached the HTTP server after creating and re-enabling the forward. Connections timed out before creation, after disabling, and after deletion. On 26.7 an inbound LAN block tied with the default quick pass at sequence 1 and traffic still passed. A floating block restricted to the test client, server and TCP port stopped it without modifying either default LAN rule.

The tests cover configuration and selected HTTP flows. They do not establish a VPN handshake, resolve DNS from a client, download public blocklists, prove translation by a custom outbound mapping, upgrade firmware, or migrate a production configuration.
