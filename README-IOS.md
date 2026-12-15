# Group Intercom — iPhone (iOS) version

Group Intercom is a Bluetooth push-to-talk group walkie-talkie. One phone
starts a group (the **host**), other phones join it, and anyone can hold the
talk button to speak to the whole group. It works over Bluetooth Low Energy
(BLE) only — **no internet, no SIM signal, no server**. Range is roughly
10–30 metres, like any Bluetooth connection.

This is the iPhone version (version 1.3, build 4, iOS 16 or newer). It speaks
the same protocol as the Android app, so **iPhone and Android phones can join
the same group** — an Android phone can host and an iPhone can join, or the
other way round.

> **Important, honestly:** Apple does not let you install an app file
> directly like an Android APK. The build produced by GitHub Actions is an
> **unsigned IPA** — it will **not** install by tapping it. You need one of
> the three routes below. Route A is free and works from a Windows PC.

---

## Route A — Free: GitHub Actions + AltStore / SideStore (Windows PC, no Mac)

This is the recommended free route if you have a Windows PC and an iPhone.

**What you get:** the app on your iPhone, signed with your own free Apple ID.
**The catch:** free signing expires after **7 days**. AltStore refreshes it
automatically when your iPhone and PC are on the same Wi-Fi and AltServer is
running on the PC. If it expires, just refresh it — your group/settings are
not lost. A free Apple ID also allows only 3 sideloaded apps at a time.

### Step 1 — Build the unsigned IPA on GitHub (free)

1. Create a free account at [github.com](https://github.com) if you don't
   have one.
2. Create a new repository (public or private — both work; Actions minutes
   are free on public repos and limited-but-enough on private ones).
3. Upload the **contents of this `ios/` folder** as the repository root.
   The repo root must contain `.github/workflows/build-ios.yml`,
   `GroupIntercom/`, and this README — **not** an `ios/` folder wrapping
   them. (GitHub only runs workflows at the repo root.)
4. Open the **Actions** tab in your repo. The "Build iOS (unsigned IPA)"
   workflow runs automatically on push, or press **Run workflow** to start
   it manually.
5. When it finishes green (a few minutes), open the run and download the
   **GroupIntercom-unsigned-ipa** artifact. Unzip it to get
   `GroupIntercom-unsigned.ipa`.

If the build fails (red), download the **xcodebuild-log** artifact from the
same run and send that log back — it contains the exact compile error. The
first build may show small compile errors because this code was written
without a Mac to test on; the log is how they get fixed.

### Step 2 — Install AltStore on the iPhone (one time)

1. On your Windows PC, install **iTunes** and **iCloud** from Apple's
   website (the versions from apple.com, not the Microsoft Store versions —
   AltStore needs those).
2. Download **AltServer** for Windows from
   [altstore.io](https://altstore.io) and install it. It runs in the system
   tray (bottom-right, near the clock).
3. Connect the iPhone to the PC with a USB cable. Unlock the iPhone and tap
   **Trust** if asked.
4. Click the AltServer tray icon → **Install AltStore** → choose your
   iPhone. Enter your **free Apple ID** email and password when asked.
   (This goes to Apple to sign the app — use an Apple ID you control.
   An app-specific password may be needed if two-factor authentication
   causes trouble; AltStore's site explains this.)
5. On the iPhone: **Settings → General → VPN & Device Management** → tap
   your Apple ID → **Trust**. Now AltStore opens.

   *SideStore is a similar alternative that refreshes on the phone itself
   using a local VPN instead of a PC. Either one works; AltStore is the
   simpler first try.*

### Step 3 — Install Group Intercom

1. Copy `GroupIntercom-unsigned.ipa` to your iPhone (Files app, AirDrop
   from another Apple device, or download it on the phone from GitHub).
2. Open **AltStore → My Apps → +** (top-left) and pick the IPA file.
3. Wait for it to install, then open **Group Intercom** from the home
   screen. Allow **Bluetooth** and **Microphone** when asked — the app
   cannot work without them.
4. **Keep it alive:** leave AltServer running on the PC and connect the
   iPhone to the same Wi-Fi regularly (or plug it in by USB) so AltStore
   refreshes the 7-day signature before it expires. In AltStore →
   Settings you can enable background refresh.

---

## Route B — Free: Mac + Xcode (if you ever have a Mac)

1. Install **Xcode** from the Mac App Store (free, large download).
2. Open `GroupIntercom/GroupIntercom.xcodeproj`.
3. Select the **GroupIntercom** target → **Signing & Capabilities** →
   tick "Automatically manage signing" → choose your free Apple ID as the
   **Team** (add it under Xcode → Settings → Accounts first).
4. Connect the iPhone by USB, select it as the run destination, press
   **▶ Run**.
5. On the iPhone, trust the developer profile under
   **Settings → General → VPN & Device Management**.

Same 7-day expiry as Route A; re-run from Xcode to refresh.

---

## Route C — Paid: Apple Developer Program ($99/year) → TestFlight

If this app becomes a regular thing, the paid route removes all the expiry
pain:

- Join the **Apple Developer Program** ($99/year) at
  [developer.apple.com](https://developer.apple.com).
- Archive the app in Xcode (or a signed CI build) and upload it to
  **TestFlight**.
- TestFlight builds last **90 days** each and can be shared with up to
  10,000 testers by a simple link — no PC, no AltStore, no 7-day refresh.
- This is also the only route to putting the app on the App Store.

Until then, Route A is enough for testing with your own phones.

---

## How to test (Android + iPhone together)

Do these in order. Keep both phones close (same room) and Bluetooth ON.

1. **Android hosts, iPhone joins**
   - Android: open Group Intercom → start/host a group. Note the group name.
   - iPhone: open Group Intercom → the group should appear in the list →
     tap to join.
   - Hold the talk button on the iPhone and speak — the Android phone
     should play your voice. Then talk from Android — the iPhone should
     play it.
2. **iPhone hosts, Android joins**
   - Leave/end the group on both. Start the group on the **iPhone** this
     time, then join from Android. Talk both ways again.
   - The iPhone's group/host name is sent as the Bluetooth local name, so
     the Android phone should see that name in its list.
3. **Earbuds test**
   - While in a group, connect earbuds (Bluetooth or wired) to the iPhone.
     The audio pill in the app should switch to **Earbuds**, and both your
     voice (mic) and the group's voices should go through the earbuds.
   - Disconnect the earbuds mid-group. The pill should switch back to
     **Phone speaker**, and audio should continue on the phone.
4. **Run Check**
   - Tap **Run Check** in the app. It self-tests Bluetooth, microphone and
     audio routing and writes the result into the **STATUS** log on screen.
5. **If anything is stuck**
   - Take a screenshot showing the **STATUS** log (and the audio pill) and
     send it back. The STATUS lines say exactly where it stopped — that is
     much faster than guessing.

---

## Known limits (so there are no surprises)

- **Range:** about 10–30 m, less through walls. This is Bluetooth, not
  internet — there is no long-distance mode.
- **One speaker at a time:** push-to-talk, like a real walkie-talkie. If two
  people hold talk together, voices will clash.
- **Keep the app open:** background Bluetooth on iOS is limited by Apple.
  The app declares Bluetooth/audio background modes, but for a reliable
  group, keep Group Intercom open on screen while talking. Locking the
  phone or switching apps for a long time can drop the connection.
- **Host matters:** if the host phone leaves, closes the app, or goes out of
  range, the group ends. Everyone rejoins a new group.
- **iPhone host name:** shown to Android phones via the Bluetooth local
  name; iOS may sometimes show a generic name instead — the group still
  works, only the label differs.
- **First build:** this code was written without a Mac, so the first GitHub
  Actions build may fail with small compile errors. That is expected and
  fixable — download the **xcodebuild-log** artifact and send it back.

---

## Roman Urdu me short summary

Ye **Group Intercom ka iPhone version** hai — Bluetooth par chalne wala
push-to-talk group walkie-talkie, internet ke baghair. Android aur iPhone
**ek hi group** me join ho sakte hain: Android host kare to iPhone join,
iPhone host kare to Android join.

Apple APK ki tarah direct install nahi karne deta, is liye teen tareeqay
hain:

1. **Free (Windows PC se):** GitHub Actions se unsigned IPA banao, phir
   **AltStore** se apni free Apple ID ke sath iPhone par install karo.
   Har **7 din** baad refresh hota hai — PC par AltServer chalta rahe aur
   phone usi Wi-Fi par ho to khud refresh ho jata hai.
2. **Free (Mac ho to):** Xcode me project kholo, free Apple ID se sign
   karke iPhone par run karo. Ye bhi 7 din wala hai.
3. **Paid ($99/saal):** Apple Developer Program le kar **TestFlight** par
   daal do — build **90 din** chalta hai, link se share bhi ho jata hai,
   7 din ki tension khatam.

**Note:** unsigned IPA akeli install **nahi** hogi — AltStore (ya paid
signing) lazmi hai.

**Test aise karo:** pehle Android host + iPhone join, phir iPhone host +
Android join, dono taraf se bol kar check karo. Phir group ke darmiyan
earbuds lagao/nikalo — audio pill **Earbuds / Phone speaker** me switch
hona chahiye. **Run Check** bhi chalao. Kahin atke to **STATUS** log ka
screenshot bhej do, usi se pata chalega masla kahan hai.

**Limits:** range 10–30 meter, ek waqt me ek hi banda bol sakta hai, app
khuli rakho (background me iOS Bluetooth rok deta hai). Pehli GitHub build
me chhoti compile errors aa sakti hain kyunki code Mac ke baghair likha
gaya hai — aisa ho to Actions run se **xcodebuild-log** download karke
bhej do, usi se fix ho jayega.


## v1.3 changes (cross-platform join fix)

After the first real Android+iPhone test (phones ended up in different
sessions, stale rosters, no audio either way): every group now has a
fresh **4-digit code** shown on the host screen, the join button and
the joined screen; a **CONNECTED banner** with member count + voice
packet counters; **PING/PONG heartbeat** (silent link = "connection
lost" within 10 s instead of a stale roster); scan list updates
name/code from the scan response, dedupes by code and expires stale
groups; HELLO waits for both CCCD subscriptions to confirm; audio
packet never exceeds the negotiated MTU; stale sequence/playback
state resets on leave/rejoin; mic-start failures are reported instead
of claiming "the group can hear you". Protocol tests run in GitHub
Actions (`Tests/main.swift`) before the app build.
