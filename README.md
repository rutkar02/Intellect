# Intellect ∞

Intellect is a native personal reading library for iOS 17+ and macOS 14+. Save a link or text, read offline, and track active reading across devices. Xcode builds the two apps from the same SwiftUI target.

## Run on your devices

Open [Intellect.xcodeproj](Intellect.xcodeproj) in Xcode 16 or later, select the **Intellect** scheme, choose **My Mac**, and press **Run**. The Mac target defaults to local ad hoc signing. The app works locally as soon as it launches.

For iPhone:

1. In **Xcode → Settings → Accounts**, sign in with your Apple Account. Select the **Intellect** target, open **Signing & Capabilities**, and choose your **Personal Team** with automatic signing. If the bundle identifier is already registered by another team, set an identifier unique to you. Keep your chosen identifier stable across updates.
2. Plug in your unlocked iPhone and accept its trust prompt. If needed, enable **Settings → Privacy & Security → Developer Mode**, restart, and confirm. Choose the iPhone as Xcode’s run destination and press **Run**.
3. Apple Personal Team provisioning expires after seven days. Run from Xcode again to renew it. Keep the existing app installed so it retains its local database.

[Apple Personal Team provisioning details](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## Connect both devices

1. Create one Free project in [Supabase](https://supabase.com/dashboard). Open its **SQL Editor**, paste [the migration](supabase/migrations/202611280001_intellect.sql), and run it. The migration creates the sync table, authenticated write function, and owner-only read policy.
2. In **Authentication → Users**, add your personal email and a unique password, with auto-confirm enabled. Keep email/password authentication enabled and disable public sign-ups in the Auth settings.
3. Copy your project’s `https://<reference>.supabase.co` URL and its `sb_publishable_…` key from the project’s **Connect** panel. On each device, use **Intellect → Settings → Connect Supabase** and enter the project URL, publishable key, and the same personal account. Enter your password directly in Intellect.

The first sync merges anything already saved and downloads the other device’s data. Sync runs on app activation and every 15 seconds in the foreground. For a handoff, leave the reader or switch focus to flush the last interval, and use **Sync Now** if you need immediate transfer. A newly opened reader uses the latest synced location. Signing out keeps the local library, which stays associated with its original Supabase account. After reinstalling, sign back into that account to recover previously synced data. If a Free project gets paused, restore it in the [Supabase dashboard](https://supabase.com/docs/guides/deployment/going-into-prod). Local reading and queued edits continue while the server is offline.

## Import and read

- Copy a link in X, Safari, or a newsletter. In Intellect use **+ → Import from Clipboard**, or paste into **Save Article**. On Mac, **⇧⌘V** imports the clipboard and **⌘N** opens Save Article.
- The importer uses public HTML and metadata. When X or another site requires sign-in, restricts access, or renders the article after login, open the original and paste the text you can access. For an X thread, paste the thread as one article and include its original URL. A native share extension is omitted in this build, so the clipboard route works with Personal Team signing.
- Scroll or tap to reset the inactivity timer. Change its threshold or the daily goal in Settings. On Mac, **⌘[** leaves the reader, **⇧⌘Return** toggles completion and **⌃⌘F** toggles full screen.
- Select a passage and press **Highlight**, or use **Add Note**. A selection within a paragraph can be marked inline and a selection spanning paragraphs is saved as a quote in the vault. Edits that change highlighted text can leave its stored quote in the vault without an inline mark.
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

The check script builds for macOS and unsigned iOS hardware, then checks time aggregation, timer math, persistence, sync retries and conflicts, and HTML extraction. For an installed iOS runtime, choose a simulator in Xcode and use **Run**. To run the SQL migration test with local PostgreSQL in WebAssembly, see [Tests/migration.mjs](Tests/migration.mjs).
