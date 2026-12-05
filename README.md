# Budget

A simple personal iOS app for budgeting from payday to payday.

## Features

- Setup wizard on first launch: pay day, net income, fixed costs and budgets
- Pay periods from payday to payday (e.g. 20 Nov – 19 Dec), with a weekend rule for when salary arrives early or late
- "Left to spend" = income − fixed costs − spent, plus an estimate per day until the next payday
- Fixed costs and savings with weekly, monthly, quarterly or yearly frequencies (only when due, or spread evenly)
- Default income and fixed costs for every new period, editable per period
- Payday check-in to confirm income and fixed costs, optionally carrying over last period's leftover
- "Salary came early" to start the next period today
- Extra income during a period (refunds, Tikkies)
- Category budgets per period, optionally carrying over what's left
- Period history: income, fixed costs, spent, left over and saved
- Quick expense entry: the amount field opens right away, the last-used category is preselected, and the date defaults to today
- Home Screen quick action: long-press the app icon → **New expense**
- Bank import via Enable Banking (e.g. ABN AMRO, Revolut): detect recurring payments as fixed costs, or import all transactions after review
- Automatic bank sync with a "To check" list, learned category rules and built-in shop categories
- Notifications: payday, budget at 80%/100%, weekly summary, fixed cost changes, planned payments, and fixed costs a set number of days before they're charged
- End-of-period forecast, trends per category, fixed cost check with yearly overview, bank balance check
- Savings goals, Face ID lock, receipt photos, Siri & Shortcuts ("Add an expense in Budget")
- Backup & restore, CSV export
- Home Assistant: send your numbers to a dashboard or touch screen (e.g. Tessera), see below
- All data is stored on the device with SwiftData. There's no account or server.

Requires iOS 17 or later.

## Install with AltStore

Budget needs AltStore Classic. AltStore PAL only installs apps notarized by Apple, so it can't install Budget itself, but it can install AltStore Classic.

### Without a computer

1. Install **AltStore PAL** from [altstore.io](https://altstore.io) (EU).
2. In AltStore PAL, install **AltStore Classic** (version 2.3 or later, iOS 17.4 or later).
3. In AltStore Classic, go to **Settings → Set up Remote AltServer**: install **LocalDevVPN** and sign in with your own Apple ID (a free one works).
4. Open the link below on the iPhone. It opens AltStore Classic (also when AltStore PAL is installed), adds the source, and you can install **Budget**.

With a free Apple ID, apps stop opening after 7 days unless they're refreshed. AltStore Classic refreshes Budget by itself while the iPhone is on Wi-Fi (not cellular) and connected to LocalDevVPN; check AltStore now and then to see that it worked. Your data stays on your iPhone either way.

### With a computer

Install AltStore Classic with AltServer on a Mac or Windows PC (see [faq.altstore.io](https://faq.altstore.io)), then open the link below on the iPhone.

### Add the source

<a href="https://avagomdx.github.io/budgets/install.html">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/badges/DownloadBadge_dark.png">
    <img src="docs/badges/DownloadBadge_light.png" alt="Download on AltStore" width="245" height="82">
  </picture>
</a>

Or add this source by hand (**Sources → +**):

```
https://raw.githubusercontent.com/avagomdx/budgets/main/apps.json
```

## Connect your bank

Budget reads your bank accounts (e.g. ING, Revolut) through [Enable Banking](https://enablebanking.com). Everyone uses their own free Enable Banking account and key; don't share yours. All of this works on the iPhone in Safari.

The easiest way: in Budget, go to **Settings → Bank connections → Set up step by step**. It walks you through the steps below, copies the redirect URL for you and checks your key with Enable Banking.

1. Sign up at [enablebanking.com](https://enablebanking.com) and open the Control Panel.
2. Create an application:
   - Environment: **Production**
   - Redirect URL (exactly this):
     ```
     https://avagomdx.github.io/budgets/bank-callback.html
     ```
   - Let it generate the key in the browser. The `.pem` file it downloads (named after the application ID) is saved in Files.
3. In the Control Panel, link your own accounts (log in once at each bank, e.g. ING and Revolut). A free application can only read accounts linked there.
4. In Budget, go to **Settings → Bank connections**:
   - Step 1: import the `.pem` file. The application ID is filled in from the file name, and the key stays in your iPhone's keychain. Leave the redirect URL empty.
   - Step 2: add your banks. Revolut may be listed under Lithuania (LT) if you don't find it under your own country.
   - Step 3: import your fixed costs, income or transactions, if you like.

Access to a bank ends after a while (often 90–180 days). Budget then shows "Expired, reconnect"; log in at your bank again. The redirect page only sends your bank's answer back to the app; your bank data goes nowhere else.

## Home Assistant

Budget can send a summary to [Home Assistant](https://www.home-assistant.io), for a dashboard or a touch screen like [Tessera](https://github.com/MaxGramser/homeassistant_espscreen). Home Assistant can't fetch it from the iPhone (iOS freezes apps in the background), so Budget sends it to a webhook: after every change, when you open or leave the app, and now and then in the background when iOS allows it (Background App Refresh must be on).

1. In Budget: **Settings → Home Assistant**. Fill in the address at home (e.g. `http://homeassistant.local:8123`) and, optionally, one away from home (`https://…`, such as Nabu Casa). A webhook ID is made for you.
2. Tap **Copy configuration for Home Assistant**, paste it into `configuration.yaml`, and reload Template entities (Developer tools → YAML).
3. Turn on **Send to Home Assistant** and tap **Send now**.

You get sensors such as `sensor.budget_left_to_spend` (with the period, income, fixed costs and every budget as attributes), `sensor.budget_per_day`, `sensor.budget_days_to_payday`, `sensor.budget_spent`, `sensor.budget_to_check` and `sensor.budget_money_now`.

For Tessera, add the [Custom card](https://github.com/StofLE/tessera-plugin-custom-card) tile and pick one of these sensors as its entity. Its `elements` attribute is already in the card's format:

- `sensor.budget_card_overview`: left to spend, per day, days to payday, spent, left at payday, money now, to check
- `sensor.budget_card_budgets`: a bar per budget (green, orange from 80%, red when over)
- `sensor.budget_card_goals`: a ring per savings goal

Sent: totals for the current period, budgets per category and savings goals. Not sent: transactions, shops, or bank details. The webhook ID works like a password; keep `local_only: true` in the configuration unless you use an address away from home.

## Build locally

On a Mac with Xcode 16 or later:

```bash
brew install xcodegen
xcodegen generate
open Budget.xcodeproj
```

## Tests

`BudgetTests/` holds unit tests for the money and date logic: paydays and the weekend rule, fixed costs per period, parsing typed amounts, Decimal rounding, carry-over and left to spend. The **Build & test** workflow builds the app and runs them on every push to a branch other than `main` and on pull requests, without releasing anything. Locally: open the project and press ⌘U.

## Releases

The **Build & release** GitHub Actions workflow builds an unsigned `.ipa`, publishes it as a GitHub release and updates `apps.json`. AltStore signs the app when it's installed. Put `[minor]` or `[major]` in the commit message for 1.7.0 or 2.0.0 instead of the next patch version, or an exact version like `[1.10.0]`. The release notes are the first line of the commit message (for a merge commit or a run by hand without notes: the latest real commit).

## Your data

- Amounts are calculated as `Decimal`, rounded to cents. SwiftData stores them as `Double`, unchanged since the first version, so updates never need a data migration.
- Before a new version opens the data store for the first time, the store is copied to Application Support/StoreCopies (the last 3 are kept).
- If the store can't be opened, the app shows what went wrong and lets you save the data files, instead of crashing. Nothing is deleted. Install the previous version in AltStore to get back in.
- If saving a change fails, the app says so.
- To tell you about new versions, the app reads `apps.json` from GitHub (at most once an hour), just like AltStore does.
- With Home Assistant turned on, the summary goes only to the addresses you filled in.
- When it syncs with your bank, the app tells the bank you're using it (so it may sync every time you open it). Banks want your public IP address for that, which the app gets from api.ipify.org. Nothing else is sent there.

## Project structure

| Path | Contents |
|---|---|
| `Budget/` | Swift source and assets |
| `project.yml` | XcodeGen configuration |
| `BudgetTests/` | Unit tests |
| `.github/workflows/build.yml` | Build and test workflow (branches and pull requests) |
| `.github/workflows/release.yml` | Build and release workflow |
| `scripts/update_source.py` | Generates the AltStore source (`apps.json`) |
| `icon.png` | Icon for the AltStore source |
