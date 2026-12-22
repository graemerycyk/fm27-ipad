# FM27 on iPad

Play the full Mac edition of Football Manager 27 locally on iPad. You’ll need a Mac for setup and signing renewals.

## Install with Touchline (recommended)

**[Download Touchline for Mac](https://github.com/graemerycyk/touchline/releases/latest/download/Touchline.zip)** · [Setup guide](https://github.com/graemerycyk/touchline#first-install) · [Licence](https://github.com/graemerycyk/touchline/blob/main/LICENSE)

**Touchline is the preferred way to install FM27 on your iPad.** It builds and installs your Steam copy without Terminal or an Xcode project. You’ll need an Apple silicon Mac running macOS 14 or later and full Xcode. Pair over USB, trust the Mac and enable Developer Mode. You can then use the same Wi-Fi network. USB is faster and more reliable for checking free space.

On a fresh install, review your FM24, FM26 and FM27 saves under **Choose**. Touchline finds local Mac files, cached Steam Cloud copies and saves from completed Touchline backups. If a save is missing, use **Save Game As** on the Mac to create a local copy. There’s no live Steam Cloud sync.

Already installed? Close FM27 and use **Saves → Copy saves to iPad…**. Updates back up iPad saves to your Mac. Choose an iCloud Drive folder in **Setup** for an extra copy. To convert an older career, choose the original edition in **Load Game** on iPad. Keep your original. FM26 conversion in FM27 is unverified.

For a manual install, follow steps 1–4 below.

## Requirements

- Your own unmodified **FM27 for Mac on Steam, version 27.2.1.2536568**. Open it once on the Mac and quit. Only this build is supported.
- An Apple silicon Mac with full Xcode and the iOS SDK, an Apple Account and a USB data cable. Windows and Linux are unsupported.
- An iPad with iPadOS 17 or later. Allow **10.1 GB free on the iPad** plus space for saves. For the manual build, allow about 15 GB free on each device in addition to the Mac game. iPhone is unsupported.

Check your signing expiry before travelling. Apple’s [free Personal Team profiles](https://developer.apple.com/help/account/basics/about-your-developer-account/) expire after seven days. We haven’t tested this option.

## Recommended match settings

**Very Low graphics · 2D Classic · Comprehensive highlights · 2D replays**

FM27 ran very well on an **11-inch iPad Pro (2nd generation, A12Z)** running iPadOS 27.2.1. We finished two matches without restarting. Memory use spiked when returning to the career screen.

**Save before and after matches.** Older iPads have less memory available. If iPadOS closes FM27 during a match, restart the game between matches. Other iPads remain untested.

## 1. Set up signing for a manual install

1. Add your Apple Account in Xcode. Under **Xcode → Settings → Locations → Command Line Tools**, select the full Xcode installation.
2. Connect the unlocked iPad by USB. Trust the Mac and pair the iPad with Xcode. Enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) under **Settings → Privacy & Security** on the iPad. Restart and confirm.
3. In Xcode, choose **File → New → Project → iOS → App**. Name it `fm27dev` and use a unique bundle identifier ending in **`.fm27dev`**. In **Signing & Capabilities**, select your team and automatic signing.
4. Select the physical iPad and choose **Product → Build**. Under **Products**, reveal `fm27dev.app` in Finder. Use the **Debug-iphoneos** build. Avoid **Run**, which can replace an existing game installation.

Keep the project for renewal. Extract the source ZIP or clone this repo. Open Terminal in the folder containing `build.sh`. Replace example paths, run commands in the same tab and stop on errors.

## 2. Build FM27

Keep `fm.app` in its Steam folder and the matching manifest in `steamapps`. For a custom library, set `FM27_HOME` before building, for example `export FM27_HOME="/Volumes/Games/steamapps/common/Football Manager 27"`.

Install [LZ4](https://formulae.brew.sh/formula/lz4) with [Homebrew](https://brew.sh/). Replace the example path with the full path to `fm27dev.app`.

```sh
brew install lz4
bash build.sh "/path/to/Debug-iphoneos/fm27dev.app"
```

Find `FM27.app` at the path printed after **Verified private device build at**. Move the whole output folder out of temporary storage so you can back up saves later. Keep `FM27.app`, `FM27Assets` and `asset-sizes.json` together.

## 3. Install over USB

Connect one unlocked iPad and keep FM27 closed. If updating, [back up your saves](#back-up-and-renew) first. Set `APP` to the new path of `FM27.app`.

```sh
APP="/path/to/FM27.app"
/usr/bin/python3 -I -B device.py "$APP" --install
/usr/bin/python3 -I -B transfer.py "$APP" --assets
```

**Wait for the data to verify before launching.** Running `--assets` again checks the existing files. It can’t resume or replace a partial transfer. Back up any careers before a clean installation.

## 4. Play

Open FM27 in landscape and finish the first-run screens. Tap to click, drag with one finger and scroll lists with two. To type, tap a field, then the bottom-right keyboard button. Tap **Done** to close the keyboard. The screen stays awake while the game is active.

Saves are local. Steam Cloud sync, Workshop and multiplayer are unsupported. Before travelling, disconnect USB, enable Airplane Mode and test launching, saving, quitting and reloading a copy of your career.

## Import a save

Reach the main menu once, then close FM27 in the app switcher. For a cloud career, use **Save Game As** on the Mac to create a local copy. Use the `APP` path from step 3. Choose the command for the **original game** and replace the example filename.

**FM24 career**

```sh
/usr/bin/python3 -I -B transfer.py "$APP" --fm24 "/path/to/old-career.fm"
```

In **Load Game → FM24**, choose `Imported-FM24-…` and follow the conversion prompts. Save under a new name and check it reloads from the FM27 list.

**FM27 career**

```sh
/usr/bin/python3 -I -B transfer.py "$APP" --fm27 "/path/to/current-career.fm"
```

In **Load Game → FM27**, choose `Imported-FM27-…`. Both commands create a new copy and leave the original untouched.

## Back up and renew

For FM26 originals, use **Saves → Back up saves to Mac** in Touchline. The manual backup below covers FM24, FM27 and removed saves only.

Save and quit FM27. Connect the unlocked iPad and set `APP` again if you reopened Terminal.

```sh
/usr/bin/python3 -I -B transfer.py "$APP" --backup
```

Check the new `FM27-backup-…` folder under Documents. Retry if it contains `INCOMPLETE`. To recover a deleted FM27 save, look in `Removed` and import the file with `--fm27`.

Backups require a valid signed build. If signing has expired, rebuild first and point `APP` at the new copy before backing up. Renew with the **same team and bundle identifier** and repeat steps 2 and 3. **Deleting the app can erase all local saves.**

## Credits and licence

Free for [non-commercial use](LICENSE). Commercial use of covered contributions requires a written licence from [@graemerycyk](https://github.com/graemerycyk) and agreed credit.

Based on [Ross Fisher’s macos-on-ios-public](https://github.com/zorrobyte/macos-on-ios-public/tree/c2562a333d4de4c08da4ceb4a4f1485bddb84e04) under the [MIT licence](LICENSES/MIT.txt). Unofficial project. Keep game files, signed apps, profiles and saves private.
