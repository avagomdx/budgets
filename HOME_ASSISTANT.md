# Budget on your Tessera screen

This guide shows your Budget numbers on a touch screen running [Tessera](https://github.com/MaxGramser/homeassistant_espscreen), through Home Assistant. The examples use a 4-inch Guition screen (480 × 480); every screen Tessera supports works the same way.

> The pictures below are **illustrations**: they show which numbers, colours and icons Budget sends to the screen. The exact look (font, layout) is up to Tessera.

<p>
  <img src="docs/home-assistant/dashboard.png" width="240" alt="Page with three tiles: left to spend, budgets and savings goals">
  <img src="docs/home-assistant/overview.png" width="240" alt="Overview card on a whole page">
</p>

## How it works

```
iPhone (Budget)  ──sends──▶  Home Assistant (device "Budget")  ──▶  Tessera screen
```

Budget connects to Home Assistant the same way Home Assistant's own iPhone app does: it adds itself as a **device called Budget**, with a sensor for each number. You don't edit any YAML.

Home Assistant can't ask your iPhone for data (iOS freezes apps in the background), so **Budget sends** its numbers:

- after every change (an expense, a bank sync, payday),
- when you open or leave the app,
- and now and then in the background, when iOS allows it.

**Sent:** totals for the current period, your budget per category and your savings goals.
**Not sent:** bank details. Transactions (shop and amount) only when you turn on **Send transactions**.

## What you need

- Budget 1.13 or later on your iPhone
- Home Assistant with the Mobile App integration (it's on by default, through `default_config`)
- Tessera on your screen, with the [**Custom card**](https://github.com/StofLE/tessera-plugin-custom-card) plugin (for **Whole page**: Tessera 0.4.98 or later)
- On the iPhone: **Settings → General → Background App Refresh** turned on for Budget

## Step 1: Connect Budget

1. Open Budget and go to **Settings → Home Assistant**.
2. Check **Address at home**. It's already `http://homeassistant.local:8123`, which works in most homes. If it doesn't, use the IP address of Home Assistant with its port, like `http://192.168.1.10:8123` (in Home Assistant: **Settings → System → Network**).
3. Tap **Log in to Home Assistant**.
4. The first time, iOS asks whether Budget may find devices on your local network. Tap **Allow**.
5. Home Assistant's own login page opens. Log in with your Home Assistant username and password.

That's it: Budget shows **Connected** and sends its numbers right away.

- You log in on Home Assistant's page, so Budget never sees your password.
- Budget only keeps what it needs to send its numbers. It doesn't keep anything that can control your Home Assistant.

To check: in Home Assistant go to **Settings → Devices & services → Mobile App**. There's a device called **Budget** with its sensors.

**Away from home:** with Home Assistant Cloud (Nabu Casa), Budget also sends when you're out, without extra settings. With **Tailscale**, fill in **Address away from home** with Home Assistant's Tailscale address and port (like `http://100.101.102.103:8123`, from the Tailscale app); no exit node needed, but Tailscale has to be on on your iPhone. Without either, Budget only sends while you're at home: the screen keeps the last numbers until you're back.

**If logging in doesn't work:** open **Use a token instead** in Budget. In Home Assistant, click your name at the bottom left → **Security** → **Long-lived access tokens** → **Create token**, copy it, paste it in Budget and tap **Connect**. Budget uses the token once and doesn't keep it, so you can delete it afterwards.

### The sensors

Home Assistant names them after the device, so they usually get these IDs. If not, open the **Budget** device to find them.

| Sensor | What |
|---|---|
| `sensor.budget_left_to_spend` | Left to spend this period. As attributes: the period, income, fixed costs, every budget and savings goal |
| `sensor.budget_left_at_payday` | Left at payday, as on Home (unavailable until Budget knows your money) |
| `sensor.budget_free_to_spend` | Money now minus what's still going out |
| `sensor.budget_per_day` | Free to spend per day until payday |
| `sensor.budget_days_to_payday` | Days until payday |
| `sensor.budget_still_going_out` | Fixed costs and planned payments not paid yet |
| `sensor.budget_rest_of_budgets` | What's left of this period's budgets |
| `sensor.budget_spent` | Spent this period |
| `sensor.budget_money_now` | Money now (bank + cash) |
| `sensor.budget_bank` | Bank balance |
| `sensor.budget_cash` | Cash |
| `sensor.budget_to_check` | Number of expenses under "To check" |
| `sensor.budget_transactions` | Number of expenses this period; all of them in the `items` attribute (with **Send transactions** on) |
| `sensor.budget_card_overview` | Card for Tessera: overview |
| `sensor.budget_money`, `sensor.budget_until_payday`, `sensor.budget_going_out` | Cards for Tessera: the overview in three sections |
| `sensor.budget_card_budgets` | Card for Tessera: budgets |
| `sensor.budget_card_goals` | Card for Tessera: savings goals |
| `sensor.budget_card_transactions_1` to `_3` | Cards for Tessera: your 24 newest expenses (with **Send transactions** on) |

## Step 2: The card on your Tessera screen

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

The same numbers as **Can I make it?** on Budget's Home tab:

- **Left at payday**: your money now, minus what's still going out, minus the rest of your budgets (if Home is set to **Use my budgets**). Green when you make it, red when you don't
- **Per day**: what's free to spend per day until payday
- **To payday**: the number of days until payday
- **Bank** and **Cash**, or together as **Money now** (in Budget: **Settings → Home Assistant → Bank and cash separately**)
- **Still going out**: fixed costs and planned payments that haven't been paid yet
- **Rest of budgets**: what's left of this period's budgets
- **To check**: only when there are bank expenses waiting to be checked

Until Budget knows your money (a connected bank, or a balance you filled in), the card shows **Left to spend** instead of **Left at payday**.

### The overview in sections: `sensor.budget_money`, `sensor.budget_until_payday`, `sensor.budget_going_out`

<img src="docs/home-assistant/sections.png" width="320" alt="A page with three tiles: Money, Until payday and Going out">

The same numbers as the overview card, split into three cards with their own title. Put them as three wide tiles on one page:

- **Money**: Bank, Cash and Total, side by side
- **Until payday**: Left at payday, Per day and the days to go
- **Going out**: Still going out, Rest of budgets and To check

Tapping a tile shows its numbers large (Tessera leaves the names out there), so with these cards you see two or three numbers instead of seven.

### Budgets: `sensor.budget_card_budgets`

<img src="docs/home-assistant/budgets.png" width="320" alt="Budgets card with a bar per category">

A bar per category with what you spent and its budget (`212,50 / 300 €`): **green**, **orange** from 80% and **red** when you're over.

Choose which categories are on it in Budget: **Settings → Home Assistant → Budgets on the card**. At most 8 fit on a card; a category only shows when it has a budget this period.

### Savings goals: `sensor.budget_card_goals`

<img src="docs/home-assistant/goals.png" width="320" alt="Savings goals card with a ring per goal">

A ring per savings goal with how far along it is. Green when the goal is reached.

### Transactions: `sensor.budget_card_transactions_1` to `_3`

<img src="docs/home-assistant/transactions.png" width="320" alt="Transactions card with a row per expense">

Your newest expenses of this period, 8 per card: the date and shop at the left, the amount at the right, in the colour and with the icon of its category. Orange while it still has to be checked. Put the three cards on three pages and swipe through your 24 newest expenses.

Turn this on in Budget: **Settings → Home Assistant → Send transactions** (off by default, since it sends shop names to Home Assistant). `sensor.budget_transactions` has all of this period's expenses (up to 100) in its `items` attribute, for a Home Assistant dashboard.

A card can't scroll, so a full list like in the app doesn't fit on a Tessera tile.

### A page with three tiles

<img src="docs/home-assistant/dashboard.png" width="320" alt="Page with three tiles">

This fits a 4-inch screen well: a wide overview tile at the top, budgets and savings goals side by side below it. In a small tile, Tessera shows fewer parts or smaller numbers.

## Troubleshooting

| Problem | Solution |
|---|---|
| The login page doesn't open, or Budget says it can't reach Home Assistant | Check that the iPhone is on your Wi-Fi, and that Budget may use the local network (iPhone **Settings → Privacy & Security → Local Network**). Try the IP address instead of homeassistant.local. |
| "Home Assistant didn't accept the token" | Make a new token and copy all of it (it's long). |
| "The Mobile App integration isn't on" | Add `default_config:` back to `configuration.yaml`, or add the Mobile App integration. |
| "Last sent" doesn't change | Read the red message under **Send now** in Budget. |
| Numbers lag behind | iOS decides when Budget may run in the background. Open the app for a moment and the numbers are sent right away. |
| Different icon or no icon | Budget uses [Material Design Icons](https://pictogrammers.com/library/mdi/) names. Tessera probably leaves out icons it doesn't know. |
| Start over | In Budget: **Disconnect**. In Home Assistant: **Settings → Devices & services → Mobile App → Budget → Delete**. Then log in again. |
