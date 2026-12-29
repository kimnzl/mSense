![mSense: your OPNsense firewall, as a native Mac app](Artwork/hero.png)

# mSense: a native Mac, iPhone and iPad app for your OPNsense firewall

See and manage your [OPNsense](https://opnsense.org) firewall from your Mac, iPhone or iPad. Free and open source, all of it. Built with SwiftUI and Liquid Glass, with no third-party dependencies.

mSense is an independent project. It is not affiliated with or endorsed by OPNsense or Deciso B.V.

- [What it does](#what-it-does)
- [Screenshots](#screenshots)
- [Requirements](#requirements)
- [Install on a Mac](#install-on-a-mac)
- [Install on an iPhone or iPad](#install-on-an-iphone-or-ipad)
- [Connect your firewall](#connect-your-firewall)
- [Make changes safely](#make-changes-safely)
- [Ask AI](#ask-ai)
- [Using mSense](#using-msense)
- [On iPhone and iPad](#on-iphone-and-ipad)
- [Privacy and security](#privacy-and-security)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [Changelog](CHANGELOG.md)
- [License](#license)

## What it does

- **Overview:** a plain summary of your network with live traffic, gateways, memory and services.
- **Firewall rules:** create, edit, duplicate and switch rules on or off. Every change is reviewed before it is sent. On supported releases the firewall undoes a rule change by itself unless you confirm it.
- **Ask AI:** describe a change or ask about your network. The answer comes from your own Claude, Gemini or ChatGPT subscription, or from your own model. The AI only suggests, and you review every change.
- **Devices, DHCP leases, live log:** see who is on the network and start a rule from any entry.
- **Aliases, port forwards, outbound NAT, DNS overrides, DNS blocklists, services:** the common settings in native screens.
- **Speed limits:** set how fast a device may download and upload.
- **VPN:** set up WireGuard, add devices with a QR code, or import a provider's `.conf` file.
- **Updates:** see new OPNsense releases with their notes, and install them from the app.
- **Several firewalls:** keep them all in one app and switch with a click.
- **Widgets and alerts on iPhone and iPad:** your network on the Home Screen and Lock Screen, and a notification when something is wrong.
- **iPhone and iPad with your Mac:** scan a code to bring your firewalls over and to use the AI on your Mac.
- **Legacy rules:** a guided move from OPNsense's old rules to the new ones, with checks and a recovery copy.
- **Everything else:** the OPNsense web interface is available inside the app.
- **Your look:** OLED (true black) with silver by default. Light and dark themes and any accent color are in Settings.
- **Demo mode:** try all of it with sample data, without a firewall.

## Screenshots

All of them show the built-in sample data.

![The mSense overview](Previews/Overview.png)

| Firewall rules | New rule |
| --- | --- |
| ![List of firewall rules](Previews/Rules.png) | ![Creating a firewall rule](Previews/NewRule.png) |
| **Review before sending** | **VPN** |
| ![Reviewing a rule before it is sent](Previews/Review.png) | ![WireGuard VPN with two devices](Previews/VPN.png) |
| **Devices** | **OPNsense updates** |
| ![Devices on the network](Previews/Devices.png) | ![An available OPNsense update](Previews/Update.png) |
| **Settings** | **Light theme** |
| ![Settings with themes and accent colors](Previews/Settings.png) | ![The overview in the light theme](Previews/Light.png) |

### iPhone and iPad

<p align="center">
  <a href="https://mia-ai.net/apps/msense#ios"><img src="Previews/iPhone-Film.png" width="260" alt="Watch mSense on iPhone, a 33-second video"></a><br>
  <a href="https://mia-ai.net/apps/msense#ios">Watch mSense on iPhone (33 seconds)</a>
</p>

| Overview | Ask AI | Rules | Widget and alert |
| --- | --- | --- | --- |
| ![The overview on an iPhone](Previews/iPhone-Overview.png) | ![Ask AI suggesting a rule on an iPhone](Previews/iPhone-AskAI.png) | ![Firewall rules on an iPhone](Previews/iPhone-Rules.png) | ![A widget and an alert on the Home Screen](Previews/iPhone-Widget.png) |

| iPad | iPhone Duo |
| --- | --- |
| ![The overview on an iPad](Previews/iPad.png) | ![The overview on the inside screen of an iPhone Duo](Previews/iPhoneDuo.png) |

## Requirements

| | |
| --- | --- |
| Mac | macOS 26 or later. Apple silicon or Intel. Tested on Apple silicon. |
| iPhone and iPad | iOS 26 or iPadOS 26 or later. You need a Mac with Xcode 27.1 or later to install the app. |
| Firewall | OPNsense 26.1 is recommended. The minimum supported release is 25.1. Feature availability varies by release. See the [compatibility notes and local test lab](Tests/Lab/README.md). |

## Install on a Mac

1. Download the DMG from the [latest release](https://github.com/MiaAI-Lab/mSense/releases/latest).
2. Open it and drag **mSense** to **Applications**.
3. Allow it once, as described next.

**The first time you open it,** macOS blocks mSense, because the download isn't registered with Apple:

1. Open mSense from Applications. macOS says it couldn't be opened. Click **Done**, not Move to Trash.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to the message about mSense, click **Open Anyway** and confirm with your password.

After that it opens normally. Only do this with a download from this repository. Each release lists the SHA-256 checksum of its DMG, so you can check that yours is the same. If you'd rather not allow it, [build the app yourself](#build-it-yourself) from the code.

The app opens with sample data, so you can look around and practice changes before you connect anything. Nothing in the demo reaches a real firewall. Once you are connected, **Settings → Try demo** brings it back.

**To update:** quit mSense, download the new version and drag it to Applications again. Your saved connections are kept. macOS asks you to allow the new version again, and may ask once for access to the Keychain. Choose **Always Allow**.

**To uninstall:** forget each firewall in **Settings**, then delete the app. Remove the API key on OPNsense too.

## Install on an iPhone or iPad

The app isn't in the App Store. You install it from your Mac with Xcode, which takes about ten minutes the first time. A free Apple Account is enough.

1. Install **Xcode** 27.1 or later from the App Store and open it once. When it asks which platforms to install, include **iOS**.
2. In Xcode, open **Settings → Accounts** and sign in with your Apple Account.
3. In **Terminal**, get the code and make your settings file:

   ```sh
   git clone https://github.com/MiaAI-Lab/mSense.git
   cd mSense
   cp iOS/Local.xcconfig.example iOS/Local.xcconfig
   open -e iOS/Local.xcconfig
   ```

4. Change `com.yourname.msense` to an ID of your own, using only letters, digits, dots and hyphens. Apple gives each ID to one team only, so the example itself won't work. Save the file.
5. Open the project:

   ```sh
   open iOS/HarboriOS.xcodeproj
   ```

   The project keeps its original internal name, Harbor.
6. Click **HarboriOS** at the top of the list on the left. Under **Signing & Capabilities**, choose your team for the target **Harbor**, and again for **HarborWidgets**.
7. Connect the iPhone or iPad with a cable, unlock it, and trust the Mac if it asks. Choose the device at the top of the Xcode window and press **Run** (**⌘R**).
8. The first time, the device needs two permissions. Then press **Run** again.
   - Turn on **Settings → Privacy & Security → Developer Mode**. The device restarts.
   - If the app won't open, trust yourself as its developer under **Settings → General → VPN & Device Management**.
9. Allow local network access when mSense asks.

With a **free Apple Account**, the app stops opening after seven days. Connect the device and press **Run** to renew it. Your firewalls and settings stay. With a paid Apple Developer membership it lasts up to a year.

**To update:** run `git pull` in the same folder and press **Run**. Git leaves your settings file alone.

**To skip step 6:** put your team ID in `iOS/Local.xcconfig` instead. Members find it at [developer.apple.com/account](https://developer.apple.com/account) under Membership details.

**To look around without a device:** choose a simulator instead of a device and press **Run**. No team is needed.

**To uninstall:** forget each firewall in **Settings**, then delete the app.

## Connect your firewall

If your firewalls are already in mSense on your Mac, [pair the two](#pair-with-your-mac) instead. They come along by themselves.

mSense signs in with an **API key**, never with your OPNsense password.

### 1. Create a user for mSense

In the OPNsense web interface, open **System → Access → Users** and add a user, for example `msense`. A separate user lets you limit what the app can do and remove its access at any time.

### 2. Choose what it may do

Give the user only the privileges you need:

| For | Privilege |
| --- | --- |
| Overview and System | `Lobby: Dashboard`, `Diagnostics: Netstat` |
| Interfaces | `Status: Interfaces` |
| Gateways | `System: Gateways` |
| Devices | `Diagnostics: ARP Table` |
| Firewall rules | `Firewall: Rules [new]` |
| Aliases | `Firewall: Alias: Edit` |
| Port forwards | `Firewall: NAT: Destination NAT` |
| Outbound NAT | `Firewall: NAT: Source NAT` |
| Live log | `Diagnostics: Logs: Firewall: Live View` |
| DHCP leases | `Services: Dnsmasq DNS/DHCP: Settings`, `Services: DHCP: Kea(v4)` |
| DNS overrides and DNS blocklists | `Services: Unbound` |
| Download totals in Ask AI | `Diagnostics: Netflow configuration`, `Diagnostics: Network Insight` |
| Services | `Status: Services` |
| Speed limits | `Firewall: Shaper` |
| VPN | `VPN: WireGuard: Configuration` |
| Updates | `System: Firmware` |
| Configuration history | `Diagnostics: Configuration History` |
| Legacy rules and the guided move | `All pages` |

**If mSense should be able to save changes**, check that the API user does not have `System: Deny config write`. With this privilege, mSense can still read rules, but saving a change such as renaming a rule or disabling a port forward can return HTTP 500.

Most of these allow changes as well as reading. To make mSense read-only, also add `System: Deny config write`. This stops configuration changes, but not actions such as restarting a service or installing an update, so leave out `Status: Services` and `System: Firmware` too.

`All pages` gives full control of the firewall. Use it only if you need it, and remove it afterwards.

The names are from OPNsense 26.1 and can differ in other releases. A page without its privilege shows an error. The rest of the app keeps working.

### 3. Create the key

In the list of users, use the API key button in the user's row. OPNsense downloads a small text file with a `key=` and a `secret=` line. **It is shown only once.** Treat it like a password.

### 4. Connect

1. In mSense, choose **Connect firewall**.
2. Enter the firewall's address, for example `https://192.168.1.1`. Add the port if you changed it, for example `https://192.168.1.1:8443`.
3. Choose **Import key file** and pick the downloaded file, or paste the key and secret.
4. Press **Connect**.

### 5. Check the certificate

Most firewalls use a certificate they made themselves. mSense then shows its SHA-256 fingerprint and waits. Compare it with the certificate shown under **System → Trust → Certificates** on the firewall, or by a browser on a network you trust. If they match, confirm and press **Connect** again.

mSense accepts only that certificate from then on. If it changes, check the new one before you confirm it.

Finally, delete the downloaded key file and empty the Trash. The key is now in the Keychain of your device.

### More than one firewall

Choose **Add** in **Settings**, or **Firewall → Add Firewall…** in the Mac's menu bar, and connect the next one the same way. Switch between them in the **Firewall** menu, under the name at the bottom of the sidebar, or with the button at the top of the Overview on iPhone. The names can be changed in Settings.

- Each firewall needs its own address. Two at the same address count as one.
- You can't switch while a change waits for your confirmation or OPNsense is being updated.

## Make changes safely

> [!WARNING]
> A wrong rule can lock you out of your firewall or expose your network. Back up the configuration under **System → Configuration → Backups** first, and make sure you can still reach the firewall another way, such as its console.

**OPNsense 26.7 applies firewall rule changes immediately after you confirm.** OPNsense [removed the firewall-side rollback timer](Tests/Lab/README.md#why-267-has-no-timed-rollback). **Keep changes** cancels that timer, so it is unavailable on 26.7 too. If a rule cuts off your connection, waiting won’t restore access. Verify that you can reach the firewall through a separate console before applying the change.

- **Timed rollback** was verified on 25.1, 25.7 and 26.1.6. The firewall restores the previous rules after about 60 seconds unless you choose **Keep changes**. The timer runs on the firewall even if mSense loses its connection.
- **Your first rule:** save it switched off, then switch it on. The timer needs an earlier version to go back to.
- **NAT, aliases, DNS and services** have no timed undo. You confirm them directly.
- **Port forwarding** worked through the API on 26.1.6 and 26.7. On the tested 25.1 and 25.7 releases, use the OPNsense console. mSense checks the saved match and redirect fields before applying a forward. If they differ, inspect pending settings before reloading the filter.
- **Rule order matters.** An earlier quick pass can let traffic through before a block runs. On a fresh 26.7 install, the default IPv4 LAN pass already had sequence 1. Assigning a block the same number did not stop our test connection.
- Undoing also reverts other rule changes made since the timer started, so avoid editing in two places at once.
- mSense checks that the settings were saved. It does not test that traffic flows as you intended. Existing connections can outlive a rule change, so test with a new one.
- If the outcome of a change is unclear, mSense does not try again by itself. Check the firewall first.

## Ask AI

mSense is agent-native: say what you want in plain words, and an AI you already use looks at your setup, answers, and prepares the changes for you to approve.

![Asking mSense to make the home network more secure](Previews/AskAI.png)

| Block ads | See how much you downloaded |
| --- | --- |
| ![A DNS blocklist suggested for "Block ads on my network"](Previews/AskAIAds.png) | ![Yesterday's download and upload with a chart of the week](Previews/AskAITraffic.png) |

### Guide

No firewall at hand? Everything below also works in demo mode, with sample data.

The guide shows the Mac. On iPhone and iPad it works the same, with your own model or with the AI on [your Mac](#pair-with-your-mac).

**1. Choose your AI**

Press **Ask AI** in the corner of the window, or **⌘J**. Pick one of the four and press **Use**. To change it later, press the sliders button at the top of the panel, or go to **Settings → AI assistant**.

<img src="Previews/AskAIChoose.png" width="420" alt="Choosing between Claude, Gemini, ChatGPT and your own model">

| AI | What you need on your Mac |
| --- | --- |
| Claude | [Claude Code](https://code.claude.com/docs), signed in with `claude auth login` |
| Gemini | The [Antigravity](https://antigravity.google/docs) command-line tool, signed in with `agy login` |
| ChatGPT | [Codex](https://developers.openai.com/codex/cli), signed in with `codex login` |
| Your own model | Ollama, LM Studio or another OpenAI-compatible server |

For your own model, enter the server's address, for example `http://localhost:11434/v1` for Ollama. Press **Find models**, choose one, then press **Use this**. Add a key only if your server needs one.

With a subscription, mSense runs the tool that is already on your Mac and never sees its login. Questions count toward your plan's usage limits, and each company's terms apply.

**2. Read what is sent**

The first time you use an AI, mSense shows what it sends and what it never sends. Press **Continue** to agree. The full list is under [What is sent](#what-is-sent).

**3. Ask**

Type a question or describe a change, then press **Return**. Some to start with:

| You want to | Ask |
| --- | --- |
| Check your setup | "Make my home network more secure" |
| | "Are any of my rules risky?" |
| Change something | "Block ads on my network" |
| | "Block the living room TV from the internet" |
| | "Point files.home.arpa to 192.168.1.25" |
| Find something out | "Show me how much I downloaded yesterday" |
| | "Why can't the guest network reach the printer?" |

You can keep asking in the same conversation, for example "only the TV, not the speaker" or "explain the second step". The pencil button starts a new one.

mSense remembers your conversations. Ask AI opens on the last one, also after you quit the app, and the clock button lists the earlier ones.

**4. Review and apply**

An answer can come with cards, one for each change. Press **Review** on a card to open the normal editor, already filled in. Correct anything you like, press **Review changes** to see exactly what will be sent, then apply it. Nothing changes on your firewall before that.

When access is restricted, **Show** opens a read-only preview. For record edits, compare **Current** with the highlighted **Suggested** values. Unchanged fields are omitted. If the record cannot be read, current values appear as **Unknown**. Verify them on the firewall before making a manual change.

<img src="Previews/AskAIReview.png" width="600" alt="Reviewing a DNS blocklist before it is applied">

- Rule changes have the usual 60-second undo on supported releases. Other changes, such as blocklists, don't undo themselves; edit or delete them on their own page.
- A new rule is saved switched off. The card then offers **Switch on**.
- A suggestion with a value your firewall doesn't offer is refused.

**5. Done**

The card shows a check mark, and the change is on its page and in **Change History**.

To troubleshoot a suggestion, open **Change History** and look for the **AI** badge. Expand **Details** to see which step failed and why. **Unconfirmed** means the firewall may have received the change. Check its current state before retrying. mSense saves the latest 200 entries per firewall on this device, with a separate history for the demo. Use **Copy details** to save a record and review it for private network information before sharing.

<img src="Previews/AskAIDone.png" width="420" alt="The applied suggestion marked as done">

### Good to know

- **Blocking ads** uses OPNsense's individual DNS blocklist API. We verified it on 26.1.6 and 26.7. On 25.1 and 25.7 use the Unbound page in the console. It works for devices that use the firewall for DNS. If a website stops working, open the blocklist under **DNS Blocklists** and add the site to **Never block**.
- **Download totals** need **Reporting → NetFlow** switched on in OPNsense, and count from that moment. They cover the whole network, not single devices.
- **It can't do everything.** For settings it can't change, such as updates, the answer has a button that opens the right page.

### What is sent

- **Sent with each question:** firewall rules, aliases, NAT and DNS entries, speed limits, the state of your interfaces, gateways and services, and the names and local addresses of your devices. The live log, DHCP leases and daily traffic totals are sent only when a question needs them.
- **Never sent:** your OPNsense key and secret, passwords, VPN keys, or the public address of your interfaces. An address you typed into a rule or alias is part of that rule and is sent.
- To keep everything in your own network, use your own model. A server outside it must use HTTPS.
- The tools run without access to your files, commands or the web. mSense deletes the conversation that Antigravity would otherwise keep on your Mac.

### What is kept

- The newest 100 conversations for each firewall are saved on your device only. mSense doesn't encrypt them itself, and leaves them out of backups.
- Delete one or all of them from the clock button. **Forget firewall** deletes them too.

AI makes mistakes. Read each suggestion before you apply it, above all one that allows traffic.

## Using mSense

### Rules

- Changing **Default allow LAN to any rule** or **Default allow LAN IPv6 to any rule** could lock you out of your firewall. mSense asks you to acknowledge that risk before editing either rule. Ask AI can explain these rules but cannot change them.
- A new rule starts switched off. Pick a template or fill in the fields, then choose **Review changes**. A port range uses a dash, such as `8000-8100`.
- Lower sequence numbers run first within a priority group. **Run order** shows OPNsense's own list, including automatic rules.
- **Linked port forwards** use the OPNsense **Register rule** option. On 26.1 and 26.7, use the switch in either **My rules** or **Port Forwards**. Review the traffic and confirm both effects. mSense changes the forward once and OPNsense generates or withdraws its firewall rule. Disabled pairs remain visible in **My rules**. **Pass** permits traffic inline. **Manual** keeps the two records independent. On 25.x use the OPNsense console for legacy associations.
- **Legacy** rules open in OPNsense's original editor inside the app. **Copy to native draft** makes a switched-off copy for you to check. The original stays in place.

### Speed limits

| Speed Limits | Asked in plain words |
| --- | --- |
| <img src="Previews/iPhone-Limits.png" width="260" alt="The Speed Limits page on an iPhone"> | <img src="Previews/iPhone-AskAILimit.png" width="260" alt="Ask AI suggesting a download limit for a NAS"> |

- Open **Speed Limits**, choose **Limit speed** on a device, or ask the AI. Set a download speed, an upload speed or both. You can pause a limit and resume it later.
- A limit follows the device's IPv4 address, so give the device a fixed address in OPNsense. IPv6 traffic isn't limited.
- It works on everything that passes the firewall, including traffic to your other networks. Traffic within the device's own network stays at full speed.
- mSense uses OPNsense's traffic shaper and makes one pipe and one rule for each direction. Shaper rules you made in the console stay as they are. If one of them comes first and hides a limit, mSense tells you.

### VPN

- A checklist opens the firewall rules a VPN needs in the normal editor, so you review each one.
- Device keys are made on your device, shown once and not stored in mSense.
- An imported file that covers all internet traffic is added without rerouting your network.
- OpenVPN and IPsec are set up in the OPNsense console.

### Updates

A card shows when new OPNsense software is available. Installing always asks first and may restart the firewall. While it is open, mSense asks the firewall to look for updates once a day. You can turn that off in the update window.

### Keyboard shortcuts on the Mac

| | |
| --- | --- |
| **⌘K** | Quick search |
| **⌘J** | Ask AI |
| **⌘1** to **⌘9** | Go to a page |
| **⌘N** | New rule |
| **⌘F** | Filter the list |
| **⌘R** | Refresh |
| **⌘Return** | Review an edit |
| **⌘,** | Settings |
| **Esc** | Close the details |

## On iPhone and iPad

iPhone uses tabs. iPad uses the sidebar and details of the Mac app. On iPhone Duo the outside screen uses tabs, and on the inside screen a list and its details meet at the fold.

### Pair with your Mac

Claude, Gemini and ChatGPT run through tools that only exist on a Mac. Pair the two, and Ask AI on your iPhone or iPad uses the ones on your Mac, with your own subscription. Pairing also brings over the firewalls that are saved on the Mac.

1. On the Mac, open mSense, go to **Settings** and press **Pair** at the top. A code appears.
2. On the iPhone or iPad, go to **Settings**, tap **Pair** at the top and scan the code.

> [!NOTE]
> The Mac needs mSense 1.1 or later. Version 1.0.0 can't pair.

- The Mac has to be awake with mSense running, and both devices in the same network or VPN.
- The connection is encrypted, and only devices you paired can use it.
- **Remove Mac** in Ask AI ends the pairing. The firewalls it brought stay until you forget them.
- Without a Mac, use your own model with its address.

### Widgets

Hold your finger on the Home Screen, tap **Edit → Add Widget** and choose mSense. There are widgets for the Home Screen and the Lock Screen: the state of your network, and a day of traffic. With several firewalls, hold a widget and tap **Edit Widget** to choose the one it shows.

### Alerts

Turn them on under **More → Alerts**, or in **Settings** on an iPad. They tell you about a lost internet connection, OPNsense updates, stopped services, new devices and a firewall that doesn't answer. They cover all your firewalls.

Widgets and alerts read the firewall directly, without a server in between. So the device must be at home or on your VPN, and iOS decides when apps may check in the background. An alert can take a while.

### Good to know

- Each device stores its own connections.
- Keep mSense open while a change waits for your confirmation.

## Privacy and security

- The address, key and secret are stored in the Keychain of your device. They are not synced. Only pairing copies them, straight from your Mac to your iPhone or iPad, encrypted.
- Away from home, connect through a VPN. Do not open the firewall's web interface to the internet.
- mSense talks to your firewall, and to an AI only if you set one up and ask it something. It has no accounts, analytics or servers of its own.
- **Forget firewall** deletes that firewall’s saved change history and AI conversations. Change history may include network addresses, configuration values and error messages.
- Ask AI conversations are saved on the device where you asked, until you delete them.
- It requires HTTPS and refuses redirects.
- The OPNsense console inside the app has its own sign-in. **End session** clears it from the app. Sign out in OPNsense to end it on the firewall too.
- Exported configurations are not encrypted and contain secrets. Delete them when you no longer need them.
- If a key may have leaked, delete it in OPNsense under **System → Access → Users**.
- Never put a key file, configuration backup or real log in a GitHub issue.

## Troubleshooting

mSense checks API access when you connect. Open **Settings → API access** or **System → API access** and choose **Refresh permissions** after changing privileges. The check reads pages and blank editor forms without saving or applying anything. **Readable** confirms only that read. Denied or unavailable pages and editors are disabled. Expand **Troubleshooting steps** for help. **Copy report** includes the release family, API mode, checks and logical routes. It omits credentials, hostnames and raw errors.

The supported OPNsense APIs do not reliably expose all effective privileges for the current key. For accounts with `System: Deny config write`, enable **Read-only mode** in Settings and click **Connect** to save it. This also blocks service actions, VPN changes and firmware updates in mSense. The web console has its own login and permissions. When OPNsense explicitly reports the write restriction, mSense switches the connection to read-only. An unexplained HTTP 500 alone cannot establish that. A write-specific access denial disables the affected editor. After correcting permissions, refresh and choose **Allow another attempt** in API access. No change is retried automatically.

In **Change History**, select **AI only** and filter by **Failed** or **Unconfirmed**. Search terms match across the title, stage, result and details. For example, enter `save 500` to find saves with HTTP 500 errors.

| Problem | What to do |
| --- | --- |
| "Check your API key and secret" | Import the key file again, or create a new key. |
| "Access denied" | Add the missing privilege from the table above. |
| HTTP 500 during Save | Check the API user for `System: Deny config write` even if the error doesn’t mention permissions. This privilege can cause HTTP 500 on saves while reads still work. Keep it enabled for intentional read-only access. Compare **Change History → Details** with the firewall logs and check for saved or pending changes before retrying. |
| Cannot connect | Open the same address in a browser. Check that it starts with `https://` and has the right port. If macOS blocked it, allow mSense under **System Settings → Privacy & Security → Local Network**. |
| macOS says mSense can't be opened | Allow it once under **System Settings → Privacy & Security**. See [Install on a Mac](#install-on-a-mac). |
| macOS keeps asking for the Keychain | Choose **Always Allow**. If you build the app yourself, the question returns after a rebuild unless the app is signed with an Apple Development certificate. You can create one in Xcode under **Settings → Accounts → Manage Certificates**. |
| Cannot connect from an iPhone or iPad | Allow local network access in the Settings app, under **Apps → mSense**. Away from home, connect through your VPN first. |
| Xcode: "Failed to register bundle identifier" | Someone else has that ID. Choose another in `iOS/Local.xcconfig`. |
| Xcode: "Signing requires a development team" | Choose your team for both **Harbor** and **HarborWidgets**. |
| The iPhone app no longer opens | A free signature lasts seven days. Run the app from Xcode again. |
| "Not installed" next to an AI | Install its command-line tool and open Ask AI again. mSense looks in the usual places, such as `~/.local/bin` and `/opt/homebrew/bin`. |
| The AI needs you to sign in | Run the sign-in command from the table above in Terminal. |
| Legacy rules are missing | They need `All pages`. |

To test a saved connection from Terminal, run this. It only reads, and prints counts and field names.

```sh
/Applications/mSense.app/Contents/MacOS/mSense --check-connection
```

## Development

### Build it yourself

This is the Mac app. For iPhone and iPad, see [above](#install-on-an-iphone-or-ipad).

You need Xcode 26 or later. Tested with Xcode 27.3. Install it from the App Store and open it once, so it can finish setting up. Then, in Terminal:

```sh
git clone https://github.com/MiaAI-Lab/mSense.git
cd mSense
./build.sh
mv mSense.app /Applications/
```

The script makes an app for the kind of Mac it runs on. To update, quit mSense, run `git pull` and `./build.sh`, and replace the app in Applications.

### Tests

```sh
swift test                          # tests, no firewall needed
open -n mSense.app --args --demo    # demo mode, ignores the saved connection
```

For iPhone and iPad, choose a simulator in Xcode and press **⌘U**.

The default tests use made-up records and an OPNsense simulator in memory. The Swift package keeps its original internal name, Harbor.

Use the [Docker lab guide](Tests/Lab/README.md) to boot an isolated OPNsense VM, run authenticated API tests and validate firewall changes with traffic between two Linux clients. The guide explains how to [use existing ISOs or extract verified archives](Tests/Lab/README.md#choose-installer-media). It also covers [checking the matching release tags](Tests/Lab/README.md#check-the-opnsense-api-source) in the [OPNsense API source repository](https://github.com/opnsense/core.git).

| Folder | Contents |
| --- | --- |
| `Sources/Harbor` | The app, shared by Mac, iPhone and iPad |
| `iOS` | The Xcode project for iPhone and iPad, and the widgets |
| `Tests/HarborTests` | Tests and the firewall simulator |
| `Tests/Lab` | Docker lab, release checks and validation results |
| `Artwork` | The icon, the script that draws it and the README image |

Reference: [API access](https://docs.opnsense.org/development/how-tos/api.html) · [Firewall API](https://docs.opnsense.org/development/api/core/firewall.html) · [Rule order](https://docs.opnsense.org/manual/firewall.html)

## License

[MIT](LICENSE)
