# AsBuilt iPhone app

LiDAR scanning app for iPhone Pro models (iOS 17 or newer). GitHub Actions tests it and builds an **unsigned IPA**, so no Mac is needed.

This is a copy of the app code for building. Development happens elsewhere. No open-source licence is given.

## Build
Actions › **Build unsigned IPA** › **Run workflow**. A push to `main` also starts it. When the run is green, download **AsBuilt-unsigned** under **Artifacts**.

## Install with Sideloadly (Windows)
1. Install iTunes and iCloud from apple.com (not the Microsoft Store versions), then Sideloadly from sideloadly.io.
2. Connect the iPhone by USB, unlock it, tap **Trust**.
3. Unzip the download, drag `AsBuilt-unsigned.ipa` into Sideloadly, enter your Apple ID, press **Start**.
4. On the iPhone: Settings › General › VPN & Device Management › your Apple ID › **Trust**.
5. Settings › Privacy & Security › **Developer Mode** › on, restart.
6. A free Apple ID signs for 7 days: run Sideloadly again each week (projects are kept).
