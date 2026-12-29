# Hours

A timesheet app for Mac, with a web version that syncs to the same account. You log each day, and every two weeks it exports a timesheet to send to your manager.

Made by Ermia Koosha.

## What it does

- **Clock in and out** from the window or the menu bar, with pauses.
- **Edit any day** in a two-week grid. Worked hours can differ from the clock times, and the timesheet marks those days as adjusted.
- **Type just the hours** if you don't have the times. The start and end stay blank on the timesheet.
- **Several jobs**, each with its own rate, pay cycle and daily extras.
- **Export** to an image, PDF or Excel file, with an email draft ready to send.
- **Sync** between the Mac app and the website, with accounts, invite codes and an admin page.

## How the logins work

- Accounts run on [Supabase](https://supabase.com/).
- New accounts need an invite code.
- Database rules limit each person to their own rows. Admins manage access but can't see anyone's hours or pay through the admin page.
- The Mac app keeps its sign-in in the Keychain.

## Run it

The Mac app needs macOS 14 and Apple's Command Line Tools:

```bash
./build.sh && open build/Hours.app
```

The app works without an account. To use sync, create a Supabase project, run the files in `cloud/` in number order starting with `schema.sql`, and put your project address and publishable key in `web/site/config.js` and `Sources/HoursKit/Cloud/SupabaseClient.swift`. Change the example invite codes and owner email in the `cloud/` files first.

## Checks

```bash
swift run hours-check
node web/site-check.mjs
```

The first covers pay, clock, export and sync rules in the Mac app. The second runs the web version against a pretend server.
