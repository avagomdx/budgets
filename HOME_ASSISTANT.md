# Budget op je Tessera-scherm

Met deze handleiding zie je de cijfers uit Budget op een touchscreen met [Tessera](https://github.com/MaxGramser/homeassistant_espscreen), via Home Assistant. Getest is het idee op een Guition 4 inch (480 × 480). Elk scherm dat Tessera ondersteunt werkt op dezelfde manier.

> De afbeeldingen hieronder zijn **nagebootst**: ze laten zien welke cijfers, kleuren en iconen Budget naar het scherm stuurt. Hoe het er precies uitziet (lettertype, plaatsing) bepaalt Tessera zelf.

<p>
  <img src="docs/home-assistant/dashboard.png" width="240" alt="Pagina met drie tegels: te besteden, budgetten en spaardoelen">
  <img src="docs/home-assistant/overview.png" width="240" alt="Overzichtskaart op een hele pagina">
</p>

## Hoe het werkt

```
iPhone (Budget)  ──stuurt──▶  Home Assistant (sensors)  ──▶  Tessera-scherm
```

Home Assistant kan je iPhone niet om gegevens vragen: iOS bevriest apps op de achtergrond. Daarom **stuurt Budget zelf** een samenvatting naar Home Assistant:

- na elke wijziging (uitgave, bank-sync, betaaldag),
- als je de app opent of verlaat,
- en af en toe op de achtergrond, als iOS dat toestaat.

Home Assistant bewaart de laatste stand, ook na een herstart. Het scherm laat dus altijd de laatste cijfers zien.

**Wat wordt verstuurd:** totalen van de huidige periode, je budget per categorie en je spaardoelen.
**Wat niet:** losse transacties, winkels en bankgegevens.

## Wat je nodig hebt

- Budget 1.12.1 of nieuwer op je iPhone
- Home Assistant 2024.10 of nieuwer
- Tessera op je scherm, met de plugin [**Custom card**](https://github.com/StofLE/tessera-plugin-custom-card) (voor **Whole page**: Tessera 0.4.98 of nieuwer)
- Op de iPhone: **Instellingen → Algemeen → Ververs op achtergrond** aan voor Budget

## Stap 1: Budget koppelen

Open Budget en ga naar **Settings → Home Assistant**. Bovenaan staan dezelfde stappen als hier.

- **Address at home** staat al op `http://homeassistant.local:8123`. Dat werkt in de meeste huizen. Werkt het niet, vul dan het IP-adres van Home Assistant in met de poort, bijvoorbeeld `http://192.168.1.10:8123`. Het IP-adres vind je in Home Assistant onder **Instellingen → Systeem → Netwerk**.
- **Address away from home** is optioneel. Vul het alleen in als je Home Assistant ook buitenshuis bereikt, bijvoorbeeld met Nabu Casa (`https://….ui.nabu.casa`). Laat je het leeg, dan stuurt Budget alleen als je thuis bent.
- **Webhook ID**: hier hoef je niets mee te doen. Budget maakt hem zelf aan en hij zit al in de configuratie die je in stap 2 kopieert. Het is een geheime code waarmee Budget naar jouw Home Assistant mag sturen, net als een wachtwoord.

De eerste keer vraagt iOS of Budget apparaten in je lokale netwerk mag vinden. Kies **Sta toe**, anders kan Budget Home Assistant thuis niet bereiken.

## Stap 2: Home Assistant instellen

1. Tik in Budget op **Copy configuration**.
2. Plak het in `configuration.yaml` van Home Assistant (bijvoorbeeld met de File editor- of Studio Code Server-add-on).
   - Heb je al een `template:`-blok? Zet dan alles vanaf `- trigger:` onder je bestaande `template:`.
3. Ga in Home Assistant naar **Ontwikkelaarshulpmiddelen → YAML** en klik op **Template-entiteiten** (of herstart Home Assistant).
4. Zet in Budget **Send to Home Assistant** aan. Budget stuurt de cijfers meteen. Je kunt ook op **Send now** tikken.
5. Controleer in Home Assistant (**Ontwikkelaarshulpmiddelen → Statussen**) of `sensor.budget_left_to_spend` een bedrag heeft.

> Home Assistant antwoordt altijd "OK", ook bij een verkeerde webhook ID. Zie je geen sensors? Kopieer de configuratie dan opnieuw uit Budget. Gebruik je alleen het thuisadres, dan staat er `local_only: true` in. Dat houdt de webhook dicht voor het internet.

### De sensors

| Sensor | Wat |
|---|---|
| `sensor.budget_left_to_spend` | Te besteden deze periode. Bij de attributen: periode, inkomen, vaste lasten, alle budgetten en spaardoelen |
| `sensor.budget_per_day` | Per dag tot je loon |
| `sensor.budget_days_to_payday` | Dagen tot je loon |
| `sensor.budget_spent` | Uitgegeven deze periode |
| `sensor.budget_left_at_payday` | Wat er bij je loon over is als je zo doorgaat |
| `sensor.budget_money_now` | Geld nu (bank + contant) |
| `sensor.budget_to_check` | Aantal uitgaven onder "To check" |
| `sensor.budget_card_overview` | Kaart voor Tessera: overzicht |
| `sensor.budget_card_budgets` | Kaart voor Tessera: budgetten |
| `sensor.budget_card_goals` | Kaart voor Tessera: spaardoelen |

## Stap 3: De kaart op je Tessera-scherm

1. Open in Home Assistant de **Tessera**-editor en kies je scherm.
2. Voeg een tegel van het type **Custom card** toe (of zet **Whole page** aan voor een kaart over de hele pagina).
3. Kies bij **Entity** een van de drie kaart-sensors:
   - `sensor.budget_card_overview`
   - `sensor.budget_card_budgets`
   - `sensor.budget_card_goals`
4. Geef de tegel een naam, bijvoorbeeld "Budget", en klik op **Save & send**.

De kaart-sensors hebben een `elements`-attribuut dat al in het formaat van Custom card staat. Je hoeft dus geen templates te schrijven.

### Overzicht: `sensor.budget_card_overview`

<img src="docs/home-assistant/overview.png" width="320" alt="Overzichtskaart">

- **Left to spend**: groen, of rood als je erover zit
- **Per day**: wat je per dag kunt uitgeven tot je loon
- **To payday**: ring met de dagen tot je loon
- **Spent**, **At payday** (verwachting) en **Money now** (bank + contant, als Budget dat weet)
- **To check**: oranje als er bank-uitgaven klaarstaan om te controleren

### Budgetten: `sensor.budget_card_budgets`

<img src="docs/home-assistant/budgets.png" width="320" alt="Budgetkaart met een balk per categorie">

Een balk per categorie, van € 0 tot je budget: **groen**, **oranje** vanaf 80% en **rood** als je erover zit. Heb je meer dan 8 categorieën, dan zie je de 8 grootste budgetten (een kaart heeft maximaal 8 onderdelen).

### Spaardoelen: `sensor.budget_card_goals`

<img src="docs/home-assistant/goals.png" width="320" alt="Spaardoelenkaart met een ring per doel">

Een ring per spaardoel met het percentage. Groen als het doel bereikt is.

### Een pagina met drie tegels

<img src="docs/home-assistant/dashboard.png" width="320" alt="Pagina met drie tegels">

Op een 4-inch scherm past dit goed: bovenaan een brede tegel met het overzicht, daaronder budgetten en spaardoelen naast elkaar. In een kleine tegel laat Tessera minder onderdelen of kleinere getallen zien.

## Problemen oplossen

| Probleem | Oplossing |
|---|---|
| Sensors bestaan niet | Template-entiteiten opnieuw laden en daarna **Send now** in Budget. De sensors verschijnen pas na het eerste bericht. |
| "Last sent" blijft oud | Kijk naar de rode melding onder **Send now** in Budget. Controleer het adres en of de iPhone op je wifi zit. |
| Werkt thuis, buiten niet | Vul een `https://`-adres in voor buiten en kopieer de configuratie opnieuw (dan staat er `local_only: false`). |
| Cijfers lopen achter | iOS bepaalt wanneer Budget op de achtergrond mag draaien. Open de app even, dan worden de cijfers direct verstuurd. |
| Ander icoon of geen icoon | Budget gebruikt [Material Design Icons](https://pictogrammers.com/library/mdi/)-namen. Onbekende iconen laat Tessera waarschijnlijk weg. |
| Nieuwe webhook ID gemaakt | Kopieer de configuratie opnieuw naar Home Assistant en laad de templates opnieuw. |
