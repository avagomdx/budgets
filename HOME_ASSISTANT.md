# Budget on your Tessera screen

This guide shows your Budget numbers on a touch screen running [Tessera](https://github.com/MaxGramser/homeassistant_espscreen), through Home Assistant. The examples use a 4-inch Guition screen (480 × 480); every screen Tessera supports works the same way.

> The pictures below are **illustrations**: they show which numbers, colours and icons Budget sends to the screen. The exact look (font, layout) is up to Tessera.

<p>
  <img src="docs/home-assistant/dashboard.png" width="240" alt="Page with three tiles: left to spend, budgets and savings goals">
  <img src="docs/home-assistant/overview.png" width="240" alt="Overview card on a whole page">
</p>

## How it works

```
iPhone (Budget)  ──sends──▶  Home Assistant (sensors)  ──▶  Tessera screen
```

Home Assistant can't ask your iPhone for data: iOS freezes apps in the background. So **Budget sends** a summary to Home Assistant itself:

- after every change (an expense, a bank sync, payday),
- when you open or leave the app,
- and now and then in the background, when iOS allows it.

Home Assistant keeps the latest numbers, also after a restart, so the screen always shows the most recent ones.

**Sent:** totals for the current period, your budget per category and your savings goals.
**Not sent:** transactions, shops or bank details.

## What you need

- Budget 1.12.1 or later on your iPhone
- Home Assistant 2024.10 or later
- Tessera on your screen, with the [**Custom card**](https://github.com/StofLE/tessera-plugin-custom-card) plugin (for **Whole page**: Tessera 0.4.98 or later)
- On the iPhone: **Settings → General → Background App Refresh** turned on for Budget

## Step 1: Connect Budget

Open Budget and go to **Settings → Home Assistant**. The same steps are listed at the top.

- **Address at home** is already set to `http://homeassistant.local:8123`, which works in most homes. If it doesn't, fill in the IP address of Home Assistant with its port, like `http://192.168.1.10:8123`. You find the IP address in Home Assistant under **Settings → System → Network**.
- **Address away from home** is optional. Only fill it in if you also reach Home Assistant outside your home, like with Nabu Casa (`https://….ui.nabu.casa`). If you leave it empty, Budget only sends while you're at home.
- **Webhook ID**: you don't have to do anything with it. Budget makes it, and it's already in the configuration you copy in step 2. It's the secret code that lets Budget send to your Home Assistant, like a password.

The first time, iOS asks whether Budget may find devices on your local network. Tap **Allow**, or Budget can't reach Home Assistant at home.

## Step 2: Set up Home Assistant

1. In Budget, tap **Copy configuration**.
2. Paste it into Home Assistant's `configuration.yaml` (for example with the File editor or Studio Code Server add-on).
   - Already have a `template:` section? Then put everything from `- trigger:` under your existing `template:`.
3. In Home Assistant, go to **Developer tools → YAML** and click **Template entities** (or restart Home Assistant).
4. In Budget, turn on **Send to Home Assistant**. Budget sends its numbers right away; you can also tap **Send now**.
5. Check in Home Assistant (**Developer tools → States**) that `sensor.budget_left_to_spend` has an amount.

> Home Assistant always answers "OK", even with a wrong webhook ID. No sensors? Copy the configuration from Budget again. With only an address at home, the configuration has `local_only: true`, which keeps the webhook closed to the internet.

### The sensors

| Sensor | What |
|---|---|
| `sensor.budget_left_to_spend` | Left to spend this period. As attributes: the period, income, fixed costs, every budget and savings goal |
| `sensor.budget_per_day` | Per day until payday |
| `sensor.budget_days_to_payday` | Days until payday |
| `sensor.budget_spent` | Spent this period |
| `sensor.budget_left_at_payday` | What's left at payday if you keep spending like this |
| `sensor.budget_money_now` | Money now (bank + cash) |
| `sensor.budget_to_check` | Number of expenses under "To check" |
| `sensor.budget_card_overview` | Card for Tessera: overview |
| `sensor.budget_card_budgets` | Card for Tessera: budgets |
| `sensor.budget_card_goals` | Card for Tessera: savings goals |

## Step 3: The card on your Tessera screen

1. In Home Assistant, open the **Tessera** editor and pick your screen.
2. Add a **Custom card** tile (or turn on **Whole page** for a card that fills the page).
3. Under **Entity**, pick one of the three card sensors:
   - `sensor.budget_card_overview`
   - `sensor.budget_card_budgets`
   - `sensor.budget_card_goals`
4. Give the tile a name, like "Budget", and click **Save & send**.

The card sensors have an `elements` attribute that's already in Custom card's format, so you don't have to write any templates.

### Overview: `sensor.budget_card_overview`

<img src="docs/home-assistant/overview.png" width="320" alt="Overview card">

- **Left to spend**: green, or red when you're over
- **Per day**: what you can spend per day until payday
- **To payday**: a ring with the days until payday
- **Spent**, **At payday** (forecast) and **Money now** (bank + cash, when Budget knows it)
- **To check**: orange when there are bank expenses waiting to be checked

### Budgets: `sensor.budget_card_budgets`

<img src="docs/home-assistant/budgets.png" width="320" alt="Budgets card with a bar per category">

A bar per category, from 0 to its budget: **green**, **orange** from 80% and **red** when you're over. With more than 8 categories you see the 8 largest budgets (a card has at most 8 parts).

### Savings goals: `sensor.budget_card_goals`

<img src="docs/home-assistant/goals.png" width="320" alt="Savings goals card with a ring per goal">

A ring per savings goal with how far along it is. Green when the goal is reached.

### A page with three tiles

<img src="docs/home-assistant/dashboard.png" width="320" alt="Page with three tiles">

This fits a 4-inch screen well: a wide overview tile at the top, budgets and savings goals side by side below it. In a small tile, Tessera shows fewer parts or smaller numbers.

## Troubleshooting

| Problem | Solution |
|---|---|
| The sensors don't exist | Reload Template entities, then tap **Send now** in Budget. The sensors only appear after the first message. |
| "Last sent" doesn't change | Read the red message under **Send now** in Budget. Check the address, and that the iPhone is on your Wi-Fi. |
| Works at home, not away | Fill in an `https://` address for away from home and copy the configuration again (it then has `local_only: false`). |
| Numbers lag behind | iOS decides when Budget may run in the background. Open the app for a moment and the numbers are sent right away. |
| Different icon or no icon | Budget uses [Material Design Icons](https://pictogrammers.com/library/mdi/) names. Tessera probably leaves out icons it doesn't know. |
| Made a new webhook ID | Copy the configuration to Home Assistant again and reload Template entities. |
