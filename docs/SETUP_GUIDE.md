# LoudSound Setup Guide (Zero Local SDK Installs!)

Follow these one-time steps to get your private LoudSound radio station running on **both phones (Wi-Fi or mobile data/load)** without installing Flutter SDK, Android Studio, Python, or Tailscale.

---

## Step 1: Create Your Free Spotify Developer App (2 mins)

1. Go to the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) and log in with **your Spotify Premium account**.
2. Click **Create app**:
   - **App name:** `LoudSound`
   - **App description:** `Private listening party`
   - **Redirect URIs** (add **BOTH** of these):
     - `http://127.0.0.1:8765/auth/callback` *(for Windows PC Host)*
     - `loudsound://auth/callback` *(for Mobile Host Mode on your phone)*
   - Check **Web API** under *Which API/SDKs are you planning to use?*
3. Click **Save**, open **Settings**, and copy your **Client ID** (`SPOTIFY_CLIENT_ID`).
   *(We use OAuth 2.0 PKCE, so you never need to copy or expose a Client Secret!)*

---

## Step 2: Set Up Your Free Cloud Relay on Cloudflare (3 mins, No Credit Card)

1. Sign up for a free account at [dash.cloudflare.com](https://dash.cloudflare.com/sign-up).
2. In the left sidebar, open **Workers & Pages** once so Cloudflare creates your free `*.workers.dev` subdomain (e.g. `loudsound-relay.<your-subdomain>.workers.dev`).
3. Create a deploy API token:
   - Click your profile icon (top right) → **My Profile** → **API Tokens** → **Create Token**.
   - Use the **Edit Cloudflare Workers** template → **Continue to summary** → **Create Token**.
   - Copy the generated token.
4. Also copy your **Account ID** (found on the right sidebar of **Workers & Pages**).

---

## Step 3: Add Secrets to GitHub & Trigger Your First Cloud Build (2 mins)

Open your GitHub repository (`https://github.com/jcsorianoplp/LoudSound`) → **Settings** → **Secrets and variables** → **Actions** → **New repository secret**:

| Secret Name | Value | Required? |
| :--- | :--- | :--- |
| `CLOUDFLARE_API_TOKEN` | Your Cloudflare Workers API token from Step 2 | Yes (auto-deploys Relay) |
| `CLOUDFLARE_ACCOUNT_ID` | Your Cloudflare Account ID from Step 2 | Yes (auto-deploys Relay) |
| `LOUDSOUND_RELAY_URL` | `wss://loudsound-relay.<your-subdomain>.workers.dev` | Optional (pre-fills the APK!) |
| `SPOTIFY_CLIENT_ID` | Your Spotify Client ID from Step 1 | Optional (pre-fills the APK!) |

Push this repo to GitHub (`git push origin main`). GitHub Actions will automatically:
1. Test & deploy **`loudsound_relay`** to your free Cloudflare Workers URL.
2. Test & build **`LoudSoundHost-Windows.exe`** (standalone Windows Host).
3. Test & compile **`LoudSound-Android.apk`** (Flutter Android app for both phones).

---

## Step 4: Install on Both Phones

1. Open GitHub → **Actions** tab → click the latest green **LoudSound CI & Cloud Build** run.
2. Scroll down to **Artifacts**:
   - Download **`LoudSound-Android-APK`** → unzip and install `app-release.apk` on **both your phone and Kath's phone** (enable *Install unknown apps* if Android prompts).
   - *(For PC Host Mode)* Download **`LoudSoundHost-Windows`** on your laptop and unzip `LoudSoundHost-Windows.exe`.

---

## Step 5: Start Listening!

### Option A — PC Host Mode (Most Reliable, Best Audio)
1. *(Optional but recommended)* Install free [VB-Audio Virtual Cable](https://vb-audio.com/Cable/). In Windows **Settings → System → Sound → Volume mixer**, set **Spotify**'s output device to **CABLE Input**. That isolates Spotify so Windows notification sounds never broadcast to your phones!
2. Create a `.env` file next to `LoudSoundHost-Windows.exe` (copy `.env.example` and paste your `SPOTIFY_CLIENT_ID`, `RELAY_URL`, and `ROOM_CODE`).
3. Open **Spotify Desktop** and double-click **`LoudSoundHost-Windows.exe`**.
   - On first run, your browser opens once to approve Spotify access (refresh token is saved automatically).
4. On both phones, plug in your USB earphones, open **LoudSound**, enter your **Room Code** (e.g. `KATH77`), and tap **Join Party**!

### Option B — Mobile Host Mode (No PC Open!)
1. Open **Spotify** on **your** phone (logged into your Spotify Premium account).
2. Open **LoudSound** on **your** phone → tap **Host on This Phone**.
3. Sign into Spotify once inside the app, enter your **Room Code**, tap **Start Hosting**, and allow Android's audio capture prompt.
4. Play a song in Spotify and watch the live **Capture Meter** bounce!
5. Kath simply opens **LoudSound** on her phone, taps **Join Party** with the same Room Code (works on Wi-Fi or mobile data/load), and you're listening together!

---

## Upgrading TURN Bandwidth Later (Optional)

By default, `loudsound_relay` uses free Cloudflare/Google STUN (direct P2P whenever carrier networks allow) + free community Metered OpenRelay TURN fallback. If you ever want dedicated low-latency global TURN (1,000 GB/month free on Cloudflare Realtime TURN), just set `TURN_URLS`, `TURN_USERNAME`, and `TURN_CREDENTIAL` as secrets in Cloudflare Workers (`loudsound_relay`) — **no APK rebuild needed**.

