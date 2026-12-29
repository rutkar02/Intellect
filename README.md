# Intellect

Intellect is a native personal reading library for iOS 17+ and macOS 14+. Save a link or text, read offline, and track active reading across devices. Xcode builds the two apps from the same SwiftUI target.

The logo uses the [Phosphor Spiral](https://icon-sets.iconify.design/ph/spiral/) under its [MIT license](Intellect/Assets.xcassets/PhosphorLicense.dataset/LICENSE.txt).

[Download Intellect for Mac](https://github.com/rutkar02/Intellect/releases/latest) · [Privacy policy](https://rutkar02.github.io/Intellect/privacy.html)

## Install on Mac

Download `Intellect-macOS-universal.zip` from the [latest release](https://github.com/rutkar02/Intellect/releases/latest), unzip it, and drag **Intellect.app** to **Applications**. Open it from there.

### If macOS says “Intellect” Not Opened

The GitHub build is ad hoc signed and has no Apple notarization. If you downloaded it from the official release above, you can approve this specific copy in macOS.

1. Click **Done** on the warning.
2. Open **System Settings → Privacy & Security** and scroll to **Security**.
3. Click **Open Anyway** next to the message about Intellect. Authenticate if prompted, then click **Open** to confirm.

If **Open Anyway** is missing, try opening Intellect from **Applications** again, then return to **Privacy & Security**. [Apple’s first-launch instructions](https://support.apple.com/en-us/102445)

## Open source

Intellect is available under the [MIT License](LICENSE). Contributions and bug reports are welcome.

## Run on your devices

Open [Intellect.xcodeproj](Intellect.xcodeproj) in Xcode 16 or later, select the **Intellect** scheme, choose **My Mac**, and press **Run**. The Mac target defaults to local ad hoc signing. The app works locally as soon as it launches.

For iPhone:

1. In **Xcode → Settings → Accounts**, sign in with your Apple Account. Select the **Intellect** target, open **Signing & Capabilities**, and choose your **Personal Team** with automatic signing. If the bundle identifier is already registered by another team, set an identifier unique to you. Keep your chosen identifier stable across updates.
2. Plug in your unlocked iPhone and accept its trust prompt. If needed, enable **Settings → Privacy & Security → Developer Mode**, restart, and confirm. Choose the iPhone as Xcode’s run destination and press **Run**.
3. Apple Personal Team provisioning expires after seven days. Run from Xcode again to renew it. Keep the existing app installed so it retains its local database.

[Apple Personal Team provisioning details](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## Connect both devices

In a build configured for hosted sync, open **Settings → Sync → Continue with Google** and choose the same Google account on your Mac and iPhone. Intellect starts syncing after sign-in. Saving and reading on one device works without an account.

### Use your own Supabase project

1. Create one Free project in [Supabase](https://supabase.com/dashboard). Open its **SQL Editor**, paste [the migration](supabase/migrations/202611280001_intellect.sql), and run it. The migration creates the sync table, authenticated write function, and owner-only read policy.
2. In **Authentication → Users**, add your personal email and a unique password, with auto-confirm enabled. Keep email/password authentication enabled and disable public sign-ups in the Auth settings.
3. Copy your project’s `https://<reference>.supabase.co` URL and its `sb_publishable_…` key from the project’s **Connect** panel. On each device, use **Intellect → Settings → Connect Supabase** and enter the project URL, publishable key, and the same personal account. Enter your password directly in Intellect.

The first sync merges anything already saved and downloads the other device’s data. Sync runs on app activation and every 15 seconds in the foreground. For a handoff, leave the reader or switch focus to flush the last interval, and use **Sync Now** if you need immediate transfer. A newly opened reader uses the latest synced location. Signing out keeps the local library, which stays associated with its original Supabase account. After reinstalling, sign back into that account to recover previously synced data. If a Free project gets paused, restore it in the [Supabase dashboard](https://supabase.com/docs/guides/deployment/going-into-prod). Local reading and queued edits continue while the server is offline.

### Configure a hosted build

1. Create a dedicated Supabase project for the distributed app and apply the [sync migration](supabase/migrations/202611280001_intellect.sql). Keep row-level security enabled and allow new users to sign up. The migration scopes sync reads and writes to the signed-in user.
2. In Google Auth Platform, create a **Web application** OAuth client. Use the Supabase Google provider callback (`https://<project-ref>.supabase.co/auth/v1/callback`) as the Google client's authorized redirect URI. Set the intended Google OAuth audience and put the client ID and secret in **Supabase → Authentication → Sign In / Providers → Google**. Follow the [Supabase Google setup guide](https://supabase.com/docs/guides/auth/social-sign-in/auth-google).
3. Add `app.personal.intellect.oauth://callback` to the [Supabase redirect allow list](https://supabase.com/docs/guides/auth/redirect-urls).
4. Pass the same public values when building for Mac and iPhone: `INTELLECT_HOSTED_SUPABASE_URL=https://<project-ref>.supabase.co` and `INTELLECT_HOSTED_SUPABASE_KEY=sb_publishable_…`. These are Xcode build settings. Only the publishable key belongs in the app bundle. Keep the Google client secret and Supabase admin keys in their respective dashboards or secret stores.

Before distributing a hosted build, sign in on both platforms with the same account and verify a saved article appears on the second device. A library already linked to a self-hosted account stays linked to that account.

## Import and read

- Copy a link in X, Safari, or a newsletter. In Intellect, click **+** to open **Save Article** and paste the link. On Mac, **⇧⌘V** opens the form with the clipboard contents and **⌘N** opens an empty form.
- Paste a YouTube link to save its public transcript as an offline article. If YouTube doesn’t load the transcript automatically, open **Show transcript** on the original video and paste the text into Intellect.
- Public X and Twitter post links use [Xtracticle’s API](https://xtracticle.com/mcp-server) for articles, posts, and threads. Intellect sends the numeric post ID to Xtracticle. Reopen an older X entry whose body only contains labels such as “Article” and “Conversation” to repair it in place. For restricted links and unavailable sources, open the original and paste text you can access. Other sites use public HTML.
- To add Intellect to the iPhone Share Sheet, create a shortcut named **Save to Intellect** with one action, **Review Intellect Import**. In its details, enable **Show in Share Sheet**, choose **URLs** and **Text** as accepted inputs, and set the action’s input to **Shortcut Input**. The shortcut opens Intellect with the shared content prefilled for review. [Apple’s Share Sheet shortcut guide](https://support.apple.com/guide/shortcuts/launch-a-shortcut-from-another-app-apd163eb9f95/ios)
- Scroll or tap to reset the inactivity timer. Change its threshold or the daily goal in Settings. On Mac, **⌘[** leaves the reader, **⇧⌘Return** toggles completion and **⌃⌘F** toggles full screen.
- Select a passage and press **Highlight**, or use **Add Note**. Highlights are saved inline and as quotes in the vault. Edits to a highlighted passage can leave its quote in the vault without an inline mark.
- **Library → Reading History** lists saved sessions, including sessions for deleted articles.
- Settings exports a complete portable JSON snapshot, readable Markdown articles and notes, and CSV with raw and merged reading intervals.

## Architecture and measurement

- SwiftData stores records, pending writes, and the last applied server revision. WebKit renders local, escaped reader content. It also parses public HTML in an inert document. Extracted content is simplified to text and a cover where available.
- The timer starts after the reader loads and is active. It checkpoints about every ten seconds and flushes on normal lifecycle changes. A sudden termination may lose up to the last pending checkpoint. Time is measured monotonically and anchored to an absolute date. Device clocks should use automatic date and time for meaningful cross-device overlap.
- Sync sends stable record IDs, serializes each account’s writes before assigning server revisions, and pages strictly by revision. Local acknowledgement and cursor changes are durable. The record types for content, position, annotation, and article state sync independently. Simultaneous edits to the same record resolve by logical timestamp and device ID. Delete tombstones take precedence over stale edits. A deliberate re-import can create a new copy. Reading intervals stay in history when an article is deleted.
- Statistics, XP, and rewards come from the union of reading intervals. Simultaneous reading is counted once in aggregate totals. Category totals assign overlapping time to the interval that started first. Day boundaries use the viewing device’s current calendar and time zone, so daily buckets can differ between devices in different zones. A streak day requires at least one minute.

## Development checks

```sh
Scripts/check.sh
```

The check script verifies time aggregation, timer math, persistence, sync retries and conflicts, HTML extraction, and WebKit reader restoration. It then builds for macOS and unsigned iOS hardware. Run with `--core-only` to skip the app builds. Set `INTELLECT_TEST_ARTICLE_URL` to exercise anonymous URL import against a public article. To run on a simulator, install an iOS runtime in Xcode Settings → Components, then choose a simulator and press **Run**.

The optional migration test uses a temporary PostgreSQL runtime and needs no Supabase account.

```sh
test_dir=$(mktemp -d)
npm install --prefix "$test_dir" --no-save --ignore-scripts @electric-sql/pglite
PGLITE_MODULE="$test_dir/node_modules/@electric-sql/pglite/dist/index.js" node Tests/migration.mjs
```
