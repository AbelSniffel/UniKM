## UniKM / Universal Key Manager
A cross-platform app for organizing and managing your game product keys and activation codes. UniKM features Steam integration, encryption, local device sync and a themeable UI.

![Platform](https://img.shields.io/badge/Platform-Windows%20%7C%20Android%20%7C%20Linux-blue)
![Flutter](https://img.shields.io/badge/Flutter-3.50.3%2B-02569B?logo=flutter)
![Version](https://img.shields.io/badge/Version-1.4.0-purple)
![License](https://img.shields.io/badge/License-GPL--3.0-blue)


## Overview

UniKM keeps all your game keys in one place: organized, searchable, and secure. Whether you have a handful of codes or hundreds from Humble Bundle, Fanatical, Green Man Gaming bundles or from some other place, UniKM gives you a place to store them efficiently. It uses Steam to enrich your library with cover art, reviews, and tags automatically, and optionally encrypts your database so your keys stay private.

## Features

### Game Library
- Store each game's title, key, platform, cover image, notes, tags, DLC and Used status, and an optional redemption deadline
- Supported platforms: Steam, Epic Games, GOG, Origin/EA, Ubisoft, Xbox, PlayStation, Nintendo, Humble Bundle, itch.io, web links and others. The platform is detected from the key's format
- Three layouts: Grid (cover art), Regular list (not available on Mobile) and Slim list
- Game cards show chips for the platform, Steam rating, DLC, VR Only, NEW (recently added) and the days left until a deadline
- Library Stats: total, unused and soon-due keys, and breakdowns by key status, game vs DLC, deadlines and platform
- Right-click a game to copy its key, open it in the Game Editor, open its Steam page, fetch Steam data, mark it Used or delete it 
<img width="1606" height="1054" alt="image" src="https://github.com/user-attachments/assets/8bfd46e4-5543-464a-af08-22859d90079d" />

---

### Adding & Editing Games
- **Game Editor**: laid out like a store page, with the cover's art as a banner, the key with show/copy buttons, DLC / Used / Deadline toggles, notes, tags, reviews and metadata. Closing with unsaved changes asks first
- **Single Game**: add one game with the same layout, and fetch its Steam data before saving
- **Multiple Games**: paste a list of games and keys, one per line (`Title KEY`, `Title | KEY`, or a key on its own). A date after a key sets that game's deadline
- Duplicate keys are detected when adding games
- Add a cover by choosing a file, or by dropping a JPG / PNG anywhere in the window
<img width="1606" height="1054" alt="image" src="https://github.com/user-attachments/assets/e732f143-03a2-47ed-80b2-b0589e0717ad" />

---

### Search, Filters & Sorting
- Search the library by title or key
- A filters sidebar with:
  - a platform filter listing the platforms in your library
  - tag filters with their own search
  - Show only options: Deadline, DLC, VR Only, Used, No Tags and No Pictures
- Sort by deadline, title, platform, date added or rating
<img width="1606" height="1054" alt="image" src="https://github.com/user-attachments/assets/f014a0c8-2056-4815-8f97-047ced37d3f2" />

---

### Selection & Copying
- Select several games (Ctrl-click, Shift-click for a range, Ctrl-drag, or Ctrl + A) for batch actions: copy, mark Used, fetch Steam data, open Steam pages or delete
- Selected games are shown as a row of chips above the selection bar
- Copy Options: copy keys as `KEY`, `Title: KEY` or a Discord spoiler (`Title: ||KEY||`), or copy redeem links
- Open Redeem Page (Steam and GOG): opens the store's redeem page with each key filled in, then offers to mark those games as Used
<img width="1607" height="1054" alt="image" src="https://github.com/user-attachments/assets/d81120ce-3d9f-49cf-87a9-8cdd819e9d53" />

---

### Steam Integration
- Search Steam and fill in a game's cover, tags, reviews, developer and Steam AppID
- Fetch data for many games at once, with the results cached for later
- Smart title matching that handles editions, punctuation, "&" vs "and" and DLC vs Expansion naming, without matching soundtracks or other add-ons by mistake
- Steam Lookup shows the match (cached or fresh) before you save it
- Covers are downloaded and stored locally, so they show offline
<img width="1606" height="1054" alt="image" src="https://github.com/user-attachments/assets/7c0c26d6-14cf-413d-a6c4-4fb96b56e69e" />

---

### Key Security & Privacy
- **Database encryption**: AES-256-GCM with a PBKDF2-derived key. Turn it on or off, or change the password, at any time
- **Fingerprint / Face ID unlock** for encrypted databases on Android and iOS
- **Auto-lock**: an encrypted database locks again after 5 or 15 minutes without activity
- **Hide keys**: keys are masked until you reveal them
- Copied keys are cleared from the clipboard after one minute
- **Incognito** (Android and iOS): hides the app in the recent-apps preview and blocks screenshots on Android
<img width="1607" height="1054" alt="image" src="https://github.com/user-attachments/assets/c729d524-1970-4a19-9055-b1775dff397d" />

---

### Device Sync
- Sync your library between your own devices over the local network. No cloud services or accounts
- Pair devices with a 6-digit code shown on both screens
- Additions, edits and deletions sync automatically to paired devices, including cover images
- Sync data is encrypted in transit
- Supports three or more devices
<img width="1607" height="1054" alt="image" src="https://github.com/user-attachments/assets/9d30ca69-809f-46b7-b0f3-7fcc7e5af734" />

---

### Databases & Backups
- Keep separate databases for different collections (e.g., personal vs. gifts) and switch between them; recent databases are remembered for easier switching
- Automatic backups, made only when the library has changed, plus manual backups that are kept until you delete them
- A backup is made before every sync and every restore
- Restore any backup from the Backup Manager
<img width="1607" height="1054" alt="image" src="https://github.com/user-attachments/assets/87cf73b9-da71-4916-9069-da67c0a72687" />

---

### Import & Export
- Import from UniKM databases (plain or encrypted), JSON, CSV, text files, and SteamKM1 / SteamKM2 backups
- Import can add to your library or update matching games
- Export to SQLite, JSON, CSV or a simple `Title | KEY` text file
- Drop a database or backup file anywhere in the window to import it
<img width="1607" height="1054" alt="image" src="https://github.com/user-attachments/assets/92850098-a9d5-456c-b7a2-0378be6d3f9c" />

---

### Deadline Reminders
- In-app and OS notifications for keys that expire soon, expire today or have expired
- Keys marked as Used are skipped
- On Android, reminders are scheduled with the system, so they arrive even when the app is closed
<img width="546" height="131" alt="image" src="https://github.com/user-attachments/assets/062f05ff-09b7-436d-95af-0f850e85398d" />

---

### Themes & Customization
- Built-in themes (including Dark, Light, Neon and Strawberry) and a theme editor with live preview for your own, which you can import and export
- Animated gradient effects for the navigation bar, with adjustable speed
- Background patterns (Lines, Crosshatch and Stars), with angle, shape and strength controls
- Seasonal backgrounds: a Halloween scene in October and a Christmas scene in December
- Navigation panel position, expansion and button layout options
- Game card display options, and a frame rate setting
<img width="1604" height="1056" alt="image" src="https://github.com/user-attachments/assets/7bad1e92-7563-41f5-897f-8326a97f25be" />

---

### Built-in Updater
- Checks GitHub for new releases on launch (can be turned off)
- Pick any version to read its changelog and download it
- Downloads the right installer for your system and starts it
- Skip versions you don't want; updates are never forced
- Optional pre-release channel
<img width="1604" height="1056" alt="image" src="https://github.com/user-attachments/assets/6a5b8004-6b97-4144-b4d8-3fae40acb252" />

---

### Supported Platforms
| Platform | Status |
|----------|--------|
| Windows  | ✅ Fully supported |
| Linux    | ✅ Fully supported |
| Android  | ✅ Fully supported |

### Updating from 1.3.0 on Android
1.4.0 installs as a new app next to 1.3.0, which can't be updated in place. When you open it, the new app walks you through moving your library: export it from 1.3.0, import it into 1.4.0, then uninstall 1.3.0. From 1.4.0 on, updates install over the app.
Device Sync changed in 1.4.0, so update every device you sync with.

### Migrating from SteamKM1/SteamKM2 to UniKM V1.2.0+
From SteamKM1:
- Open the (+) Menu → Click on Backup Games → Select either Encrypted or Regular Json → Press OK
- Open UniKM and use Menu (☰) button on the title bar → Import Database → Select Source file or Drag the file to the source file box

From SteamKM2:
- Open the Settings Page (⚙) → Click on Backup / Export Database button → Select Standard Backup → Press Export
- Open UniKM and use Menu (☰) button on the title bar → Import Database → Select Source file or Drag the file to the source file box
