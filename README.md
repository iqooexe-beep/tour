# Touropia — Offline Tour Management

Touropia is a Flutter Android app for managing tour funds on one device. It uses SQLite locally and does not require login, Firebase, Supabase, or an internet connection for normal use.

## Included features

- Multiple independent tours with destination and optional dates
- Unlimited members and a custom budget for each member
- Deposit records by member, date, amount, and note
- Shared expenses split equally among all or selected members
- Individual expenses charged to one selected member
- Cent-accurate split allocation (remainders are distributed one paisa at a time)
- Booking records for hotels, transport, boats, and other bookings
- Pending bookings do not reduce cash; marking a booking Paid records its cost once as a shared expense
- Dashboard showing total member budget, collected money, expenses, and available tour cash
- Member settlement overview: deposits, shared expense share, personal expenses, actual remaining, and budget remaining
- PDF financial report
- Local SQLite backup and restore with a confirmation step
- Bottom navigation limited to Home and Deposit; remaining sections are in the side menu
- Transaction deletion with confirmation

## Financial rules

- **Available tour cash** = total deposits − all recorded expenses.
- **Member actual remaining** = that member's deposits − their allocated shared and individual expenses.
- **Member budget remaining** = that member's budget − their allocated expenses.
- A shared expense is allocated only to the members selected when it is created.
- An individual expense is allocated only to its selected member.
- A paid booking is added to the expense ledger once. A pending booking is not treated as money already spent.

These are separate views of the same records; member balances are not added again to the main tour cash.

## Build an Android APK with GitHub Actions

1. Create an empty GitHub repository named `touropia`.
2. Upload the contents of this folder to the repository root (not the ZIP file itself).
3. Open **Actions → Build Touropia APK → Run workflow**. A push to `main` also starts a build.
4. When the workflow finishes, open its run, scroll to **Artifacts**, and download `Touropia-Android-APK`.
5. Extract the artifact ZIP and install `app-release.apk` on your Android phone.

The workflow generates the Android platform folder, fetches Flutter packages, runs analysis, and builds a release APK.

## Important notes

- App records are stored locally on the phone. Uninstalling the app or clearing its data can remove them; use the backup feature regularly.
- Restoring a backup replaces the current local database.
- The source package is prepared for a GitHub Actions build. It has **not** been compiled or device-tested in this workspace; the first GitHub Actions run is the required build verification. Fix any build log errors before treating the APK as release-ready.
