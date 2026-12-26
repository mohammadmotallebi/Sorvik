# Changelog

All notable changes to Sorvik (called MacScan up to 1.3) are listed here. Versions follow [Semantic Versioning](https://semver.org).

## [1.8] - 2026-12-26

### New
- **Ports** section (⇧⌘O): see which program is using a port, check if a port is free, and stop the program
  to free it. Sorvik asks first, and never stops parts of macOS.
- **Security** tab in Homebrew: checks your packages for known security problems with `brew vulns`. It goes
  online (OSV.dev), so it only runs when you click **Check Now**.

## [1.7] - 2026-12-24

### New
- **Homebrew** section (⇧⌘H): see, update, find, install and remove packages, start and stop services,
  and clean up old versions. Sorvik shows what Homebrew would do and waits for your OK.
- **Node** section (⇧⌘T): see, update, find, install and remove global npm, yarn 1 and pnpm packages, for
  every Node on your Mac. You see the command and OK it first. It can also clean the caches. Packages inside
  your projects are never touched.
- **More archive kinds** with 7-Zip installed: Deflate64 ZIPs, WIM, ARJ, CHM, MSI, Windows installers,
  `.lzma` and disk images.

### Changed
- Archives looks at the file itself, so a ZIP with a wrong or missing ending still opens. `.jar`, `.apk`,
  `.epub` and other ZIP-based files open too.
- Sorvik asks before quitting while Homebrew or a Node tool is still working.

## [1.6] - 2026-12-21

### New
- **Split archives** in Archives: `.7z.001`, `.zip.001`, `.part1.rar`, `.r00` and `.z01` sets open from any
  part, also from Finder. Sorvik says which parts are missing or still downloading. With 7-Zip installed it
  reads the parts directly; without it, split 7z and ZIP can be joined into a temp copy first.

### Fixed
- Extracting to an ExFAT drive no longer says "Not enough space" when there is plenty.
- A 7z file macOS's tools can't read now says so and points to 7-Zip, instead of a vague error.

## [1.5] - 2026-12-11

### New
- **Monitor** section (⇧⌘J): live CPU (every core), memory, GPU, network and disk use with a chart of
  the last minute, and the busiest apps by CPU or memory. It only measures while the section is open.

### Changed
- Updates install in place with a progress bar.
- Extracting an archive with a damaged file no longer stops everything: the good files come out,
  the damaged ones are left out and listed.

## [1.4.1] - 2026-12-04

### Fixed
- The extract progress bar no longer stops at one spot while a big file comes out, and it now moves
  for 7z and RAR files too.
- Opening a disk image to install an app tries again when macOS says it's busy.

## [1.4] - 2026-12-02

### Changed
- **MacScan is now Sorvik**, with a new icon. On first launch your settings, scan history, quarantine,
  ClamAV database and VirusTotal key move over by themselves, the old background agents are replaced,
  and the old MacScan app goes to the Trash. Coming from 1.3, download this version by hand once:
  the in-app update can't switch to the new name.

### New
- **Archives** section (⇧⌘A): look inside, extract and create ZIP, 7z, tar, gz and more. Warns about
  unsafe paths, zip bombs and apps inside. "Extract with Sorvik" and "Compress with Sorvik" in Finder's
  right-click menu.
- **Scan files inside an archive**: pick files and choose Scan Selected, or Scan Contents for the whole
  archive. A temp copy is scanned, then deleted.
- Password archives now show as a warning ("couldn't be checked inside") instead of clean.
- Archives over the size limit show as "Too big to check" instead of a quiet skip, with Open in Archives.

## [1.3] - 2026-12-02

### New
- **Drives** section (⇧⌘G): every disk with its partitions and volumes, format, free space and health.
  Mount, unmount, eject, rename, and First Aid to check or repair a volume.
- **Erase and partition external drives**: pick APFS, Mac OS Extended, ExFAT or FAT32, and GUID or MBR,
  or split a drive into up to 4 parts. You type the drive's name to confirm. The startup disk and
  internal disks can't be erased here.

## [1.2] - 2026-12-02

### New
- **Updates from inside the app**: MacScan checks GitHub once a day and shows a bar when a new version
  is out. **Update Now** downloads it, checks it against GitHub's checksum, installs it and restarts.
  Turn it off in Settings › General, or use **MacScan › Check for Updates…**.
- The sidebar shows the version and a GitHub link at the bottom. Click the version to check for updates.

## [1.1] - 2026-12-02

### New
- **System** section (⇧⌘M): your Mac, battery health and charger, storage, USB and Thunderbolt,
  Wi-Fi, network, Bluetooth and displays in one place, with Copy Report.
- **Drive speed test**: test how fast a USB or Thunderbolt drive really writes and reads, and see
  whether the drive or the cable/port is the limit.
- Warnings for a worn battery, a failing or almost full disk, weak Wi-Fi security, and drives stuck
  at USB 2 speed.

## [1.0] - 2026-11-26

First public release.

### Scanning
- ClamAV signature scanning and YARA rules, including Apple's XProtect rules from your own macOS.
- App integrity and signer checks: code signature, Gatekeeper/notarization, self-signed apps, and apps
  that impersonate well-known publishers.
- Running Processes, Browser Extensions and Startup Items scans.
- Full Check, with a summary of what changed since the last check and a trend chart.

### Your Mac
- Security check (SIP, Gatekeeper, FileVault, firewall, updates, signs of tampering), Privacy
  permissions, Network, Disk Usage, Battery and Install sections.
- Quarantine, a complete uninstaller, and leftovers of removed apps.

### Optional
- Background scans (scheduled, new downloads, new startup items, new apps) and a menu bar icon.
- VirusTotal hash lookup with your own API key.

### Look
- Liquid Glass design.
- Universal build (Apple Silicon and Intel).

[1.2]: https://github.com/mohammadmotallebi/MacScan/releases/tag/v1.2
[1.1]: https://github.com/mohammadmotallebi/MacScan/releases/tag/v1.1
[1.0]: https://github.com/mohammadmotallebi/MacScan/releases/tag/v1.0
