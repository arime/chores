# Releasing

## Database changes

Migrations live in `supabase/migrations/`. Test locally, then apply them yourself:

    supabase db reset && supabase test db
    supabase link --project-ref <project-ref>
    supabase db push

### The installed base must keep working

A TestFlight or App Store build talks only to hosted Supabase, and migrations are
pushed before the new build exists. So the shipped client always runs against the new
schema for a while, and **a migration must never break it**:

- **Expand, never contract.** Add columns, tables, views and RPCs. Do not drop,
  rename, narrow or retype anything a shipped build reads or writes, or change a
  unique constraint a shipped upsert relies on.
- **A new `not null` column needs a default or a `before insert` trigger.**
- **When the new client writes a different column, keep both and sync them with a
  trigger** (`chores.is_archived` ↔ `archived_on`).
- **Give the new client a new read path** (a view or an RPC) rather than changing the
  old one (`schedule_entries_all`).
- **Prove it in pgTAP, as `authenticated`**: each call the shipped client makes is an
  assertion.

A shipped build may degrade, but not show an error or fail an edit. Remove deprecated
columns in a later migration, once no installed build uses them.

## Environments

| Build | Backend |
|---|---|
| Debug | Local stack, at the Mac's `.local` name so a phone on the same Wi-Fi reaches it |
| Debug with `-hosted` in the scheme's Run arguments | Hosted |
| Release (archive, TestFlight, App Store) | Hosted, always |

`App/Chores/Secrets.swift` holds both; copy `Secrets.swift.example` on a fresh clone.

## Versions and builds

Versions are semantic: 1.3.1 for fixes, 1.4.0 for features, 2.0.0 for a redesign. The
build number counts from 1 within a version, and a build is written 1.4.0-2.

**A bump means a build.** `tools/bump.sh patch` (or `minor`, `major`) starts a version,
`tools/bump.sh` makes its next build. Commit the project file, then upload.
`tools/testflight.sh` refuses to run unless the app's source is exactly the bump
commit's, so that commit is the build's source.

## Release checklist

1. Push any new migrations to hosted (`tools/testflight.sh` checks).
2. `swift test`, `supabase test db`, and the UI suite:

       xcodebuild -project App/Chores.xcodeproj -scheme Chores -destination 'platform=iOS Simulator,name=iPhone 17' test

3. **Check Sign in with Apple by hand** on a real device. Nothing automated can reach it:
   - tap the button itself, sign in and create a family;
   - cancel Apple's sheet: it must return quietly;
   - force-quit and relaunch, then delete and reinstall and sign in: the family must
     come back both times.
4. `tools/bump.sh …`, commit, `tools/testflight.sh` (`--external` also sends it to
   external testers through Beta App Review).
5. `tools/screenshots.sh` if a screen it captures changed.
6. `tools/appstore.sh`, then `tools/appstore.sh --status`, then
   `tools/appstore.sh --submit`. This needs an App Store Connect API key with the App
   Manager role, and `docs/appstore/review-contact.json` (gitignored; copy the example).
7. Tag the submitted build:

       git tag -a v1.4.0 "$(tools/build-commit.sh 1.4.0-2)" -m 'App Store 1.4.0 — build 2'
       git push origin v1.4.0

   If review rejects it and another build is submitted, move the tag with `-f` and
   push it with `--force`.

Every script explains its options with `--help`.

## What shipped as what

App Store Connect knows build numbers, not commits. `tools/build-commit.sh 1.4.0-2`
prints the commit a build came from, and the `v…` tags say which builds were released.
The squashed commit of 30 November 2026 is not the source of any shipped build, and no
release before it is tagged.

## The App Privacy answers

Answered by hand in App Store Connect, and they must match
`App/Chores/PrivacyInfo.xcprivacy`. All collected, linked to the user, not used for
tracking, for app functionality:

| Data | What it is |
|---|---|
| Contact Info → Name | display names of parents and children |
| User Content → Other User Content | chores, schedule, reminder times, completions |
| Identifiers → User ID | the Supabase auth user a phone signs in as |
| Identifiers → Device ID | a parent's APNs token, for the evening reminder |

Saving the answers is not enough: press **Publish**, or the next submission fails with
`APP_DATA_USAGES_REQUIRED`. The User ID row was added on 2026-11-30 and still needs
publishing. If what the app stores changes, update the manifest, these answers and
`docs/site/privacy/` together.

## Hosted project setup, once

- **Auth:** enable Anonymous sign-ins, and the Apple provider with
  `com.metsahalme.Chores` as its client ID (no secret key needed).
- **Evening reminder:**
  1. Create an APNs key in the developer portal and note its Key ID. The Team ID is
     `DEVELOPMENT_TEAM` in the project.
  2. Set the function's secrets:

         supabase secrets set APNS_KEY_ID=<key id> APNS_TEAM_ID=<team id>
         supabase secrets set APNS_PRIVATE_KEY="$(cat AuthKey_<key id>.p8)"
         supabase secrets set EVENING_REMINDER_SECRET="$(openssl rand -hex 32)"

  3. In the SQL editor, tell the cron job where to call:

         select vault.create_secret('https://<project ref>.supabase.co/functions/v1/evening-reminder', 'evening_reminder_url');
         select vault.create_secret('<EVENING_REMINDER_SECRET>', 'evening_reminder_secret');

  4. `supabase functions deploy evening-reminder`. Sends show up in
     `evening_reminder_sends`; a job that never runs shows in `cron.job_run_details`.
- **GitHub Pages:** Source is GitHub Actions; a push touching `docs/site/` publishes.

## Troubleshooting

- **"Can't reach the server":** a free Supabase project pauses after about a week
  without traffic. Resume it in the dashboard.
- **"Couldn't sign in" with `ASAuthorizationError Code=1000`:** the Sign in with Apple
  entitlement is missing from the signed build. Check `CODE_SIGN_ENTITLEMENTS` and that
  the App ID has the capability.
- **Export fails with "doesn't include the aps-environment entitlement":** the profile
  needs regenerating, which the API key cannot do. Run `tools/testflight.sh` without
  the `ASC_*` variables so Xcode's Apple ID signs.
