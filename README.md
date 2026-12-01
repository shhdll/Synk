<h1 align="center"><img src="assets/synk_logo_transparent.png" alt="" width="48" align="absmiddle"/> Synk</h1>

<p align="center">
  <b>A mobile app for meeting new people through activities you both enjoy.</b><br/>
  Pick your interests, find group activities near you or post your own, chat with the group, then meet in person.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Flutter-02569B?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter"/>
  <img src="https://img.shields.io/badge/Dart-0175C2?style=for-the-badge&logo=dart&logoColor=white" alt="Dart"/>
  <img src="https://img.shields.io/badge/Supabase-3FCF8E?style=for-the-badge&logo=supabase&logoColor=white" alt="Supabase"/>
  <img src="https://img.shields.io/badge/Android-3DDC84?style=for-the-badge&logo=android&logoColor=white" alt="Android"/>
  <img src="https://img.shields.io/badge/iOS-000000?style=for-the-badge&logo=apple&logoColor=white" alt="iOS"/>
</p>

<p align="center">
  <a href="https://synk.cc"><img src="assets/get_the_app_badge.svg" alt="Get the app at synk.cc" height="56"/></a>
</p>

<p align="center">
  <img src="assets/screenshots/interests.png" alt="Interests" width="18%"/>
  <img src="assets/screenshots/home.png" alt="Home" width="18%"/>
  <img src="assets/screenshots/map.png" alt="Map" width="18%"/>
  <img src="assets/screenshots/chat.png" alt="Chat" width="18%"/>
  <img src="assets/screenshots/profile.png" alt="Profile" width="18%"/>
</p>

<p align="center">Made for SWE 444 at King Saud University.</p>

## What You Can Do

- **Find your thing:** Top Picks shows what fits you, and Surprise me picks one when you can't decide
- **See what's around you:** open the map and see what's happening near you
- **Show up, or start your own:** join in one tap, add it to your calendar and check in when you get there. Or post your own plan and let people come to you
- **Talk before you meet:** every activity gets a group chat with photos, voice notes, stickers and polls, so you're not walking in as a stranger
- **Make it stick:** add the people you liked, earn badges for showing up and plan the next one together

Works in Arabic and English. See everything in [docs/FEATURES.md](docs/FEATURES.md).

## Built With

- **App:** Flutter and Dart
- **Backend:** Supabase (Auth, Postgres, Realtime, Storage, Edge Functions)
- **Maps and places:** Google Maps and Google Places
- **Push notifications:** Firebase Cloud Messaging
- **Content checks:** OpenAI moderation
- **Emails:** Resend
- **Weather:** Open-Meteo
- **Website and admin:** HTML, CSS and JS on Vercel

## Project Structure

```text
synk/
├── lib/                    Flutter app
├── supabase/
│   ├── functions/          Edge functions
│   └── migrations/         Database schema and RPCs
├── landing/                Web pages and admin dashboard
├── test/                   Tests
└── docs/                   Guides
```

## Getting Started

### 1. Prerequisites

- Flutter SDK
- Android Studio with an emulator or a phone
- A Supabase project with the migrations in `supabase/migrations` applied

On iPhone? Check [docs/IOS_SETUP.md](docs/IOS_SETUP.md).

### 2. Install

```bash
git clone https://github.com/shhdll/Synk.git
cd Synk
flutter pub get
```

### 3. Environment

```bash
cp .env.example .env
```

```env
SUPABASE_URL=your_supabase_project_url
SUPABASE_ANON_KEY=your_supabase_publishable_key
```

Use the publishable key here. Never put a service-role key in the app.

### 4. Keys

| File | What it holds | Where to get it |
| :--- | :--- | :--- |
| `android/local.properties` | `MAPS_API_KEY` for Android | [Google Cloud](https://console.cloud.google.com/apis/credentials) |
| `ios/Flutter/Secrets.xcconfig` | `MAPS_API_KEY` for iOS | [Google Cloud](https://console.cloud.google.com/apis/credentials) |
| `android/app/google-services.json` | Firebase config for push notifications | [Firebase](https://console.firebase.google.com/) |

### 5. Run

```bash
flutter devices
flutter run -d <device-id>
```

<details>
<summary>Setting up Supabase</summary>

```bash
supabase link --project-ref <project-ref>
supabase db push
supabase functions deploy --use-api
```

Add `io.supabase.synk://reset-password` and `io.supabase.synk://login-callback` as redirect URLs, then set these secrets:

| Secret | Used by |
| :--- | :--- |
| `GOOGLE_PLACES_API_KEY` | `places-proxy` |
| `OPENAI_API_KEY` | `save-activity`, see [ACTIVITY_MODERATION.md](supabase/ACTIVITY_MODERATION.md) |
| `FCM_SERVICE_ACCOUNT_JSON`, `PROMOTION_WEBHOOK_SECRET` | `notify-waitlist-promotion` |
| `RESEND_API_KEY`, `SUPPORT_FROM_EMAIL`, `SUPPORT_INBOX_EMAIL`, `SUPPORT_REPLY_URL` | `submit-support`, `reply-support`, `request-admin` |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_WEBHOOK_SECRET` | `telegram-webhook` |

</details>

## Tests

```bash
flutter test      # unit and widget tests
flutter analyze   # static analysis
```

They cover things like sign-up checks, activity status, filters, search, Top Picks, Surprise me, add to calendar, chat, removing participants, the weekly streak, ratings and translations.

Activity moderation also has database and Edge Function tests; see [supabase/ACTIVITY_MODERATION.md](supabase/ACTIVITY_MODERATION.md#tests).

## Content checks and privacy

Activity titles, descriptions, location names and photos are checked by OpenAI's moderation model before they're published, and photos lose their EXIF and GPS data first. How it works, what is sent, and how to deploy or roll it back: [supabase/ACTIVITY_MODERATION.md](supabase/ACTIVITY_MODERATION.md).
