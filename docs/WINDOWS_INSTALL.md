# Installing Crossfade on iPhone from Windows (No Mac Required)

This guide walks you through installing **Crossfade (`Crossfade-iOS.ipa`)** onto your iPhone from a **Windows 10 / Windows 11** PC using **SideStore** + **iLoader** — no Mac and no paid Apple Developer account required.

---

## Prerequisites

- **iPhone** running **iOS 16.0 or newer**
- **USB-C / Lightning cable** connected directly to your Windows PC
- **Apple ID** (a free standard Apple ID works; you can also use a secondary Apple ID if preferred)
- **Wi-Fi** connection on your iPhone (needed for on-device 7-day refreshes)

---

## Step 1 — Install Apple USB Drivers on Windows

Windows needs Apple's USB drivers so it can communicate with your iPhone over cable:

1. Download and install **Apple Devices** from the Microsoft Store *(or install **iTunes** directly from Apple's website — **not** the Microsoft Store iTunes if it causes driver issues, the standalone installer works best)*.
2. Plug your iPhone into the Windows PC via USB.
3. Unlock your iPhone and tap **Trust This Computer**, then enter your iPhone passcode.

---

## Step 2 — Download `Crossfade-iOS.ipa`

1. Open the **[Releases](../../releases)** page *(or **Actions → Build Crossfade iOS (.ipa)** on the latest green run)*.
2. Download **`Crossfade-iOS.ipa`** *(if downloaded from Actions as a `.zip`, right-click → **Extract All…** to get `Crossfade-iOS.ipa`)*.

---

## Step 3 — Install SideStore with iLoader (One-Time Setup)

1. Download the latest Windows installer/executable for **[iLoader](https://github.com/nab138/iloader/releases)**.
2. Open **iLoader** on Windows while your iPhone is plugged in via USB.
   - Verify your iPhone appears under **iDevice**. If not, click **Refresh** or replug the cable.
3. On the left panel, sign in with your **Apple ID** (required by Apple to generate a 7-day free personal signing certificate).
4. Click **SideStore (Stable)** under **Installers** to install SideStore onto your iPhone.
   - *(Optional)* You can also click **Import IPA** right inside iLoader to sideload `Crossfade-iOS.ipa` immediately over USB, or do it inside SideStore in Step 5.

---

## Step 4 — Trust Certificate & Enable Developer Mode on iPhone

1. On your iPhone, open **Settings → General → VPN & Device Management**.
2. Tap your **Apple ID** under *Developer App* and tap **Trust**.
3. Open **Settings → Privacy & Security → Developer Mode**, turn it **ON**, and restart your iPhone if prompted.
4. Install **[StosVPN](https://apps.apple.com/app/stosvpn/id6744003051)** (or WireGuard with SideStore's loopback profile) from the App Store and turn it **ON** — SideStore needs this local loopback VPN to sign apps directly on your iPhone without a PC.

---

## Step 5 — Install Crossfade in SideStore

1. AirDrop, iCloud Drive, or copy `Crossfade-iOS.ipa` to the **Files** app on your iPhone.
2. Make sure **StosVPN** is connected and you are on **Wi-Fi**.
3. Open **SideStore → My Apps → `+`** (top left) and select **`Crossfade-iOS.ipa`**.
4. Wait ~15–30 seconds for SideStore to sign and install **Crossfade**.
5. Open **Crossfade** from your Home Screen and enjoy!

---

## Keeping Crossfade Active (7-Day Refresh)

Free Apple ID certificates expire every **7 days**:
- Simply connect to **Wi-Fi**, turn on **StosVPN**, open **SideStore**, and tap **Refresh All** (1 tap, no PC needed).
- Your liked songs, downloads, and YouTube Music session stay intact as long as you refresh before uninstalling.

---

## Troubleshooting (Windows)

- **iLoader doesn't see my iPhone:** Make sure **Apple Devices** or **iTunes** is installed, unlock the iPhone, tap **Trust**, and try a different USB port (avoid unpowered USB hubs).
- **"Unable to Verify App" on iPhone:** Go to **Settings → General → VPN & Device Management** and verify your certificate while connected to the internet.
- **SideStore stuck while signing:** Confirm **StosVPN** is **Connected** and you are on **Wi-Fi** (cellular data alone blocks local loopback signing on some carriers).
