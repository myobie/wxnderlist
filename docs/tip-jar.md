# Tip jar

A section in Settings for giving money to whoever runs the server. Tipping buys nothing and unlocks nothing. It's off unless the server turns it on.

## Where it shows

| Place | How you pay | Notes |
|---|---|---|
| iPhone, iPad | Apple in-app purchase (consumable, "tip" products) | Apple requires its own payments for digital tips in App Store apps. |
| Web | Stripe Payment Links | Links to Stripe's own checkout page; the server never sees card details. |

It shows when the server says it's on (`GET /tip_jar`). The apps also need the App Store to sell the products, so only App Store and TestFlight builds show it. The Mac app from the website can't use Apple's payments and doesn't show it, though the App Store still lists the tips to it: it shows the tip jar only with the App Store's receipt in it (`_MASReceipt`), which only a Mac app from the App Store has. The web shows it when there's at least one Stripe link.

## Tiers

Four, the same everywhere (`fixtures/tip_jar.json`): a cookie, a coffee, a lunch, a big thank-you. Prices are set in App Store Connect and in Stripe. The fixture's US prices only show until the store answers.

App Store product ids are the app's bundle id plus `.tip.<tier>` (for example `<bundle id>.tip.coffee`), read from the built app.

## What the server does

- `GET /tip_jar` (API) and the web Settings page read the same config: whether it's on, and the Stripe link for each tier.
- After paying on Stripe, the link sends you back to `/app/settings?thanks=1`, which opens Settings ▸ Tip Jar and says thank you. The server stores nothing about tips. Apple and Stripe keep the receipts.

## Turning it on

1. For your own builds of the apps, make four consumable in-app purchases in App Store Connect, with the product ids above.
2. In Stripe, make four Payment Links, each set to redirect after payment to `https://<server>/app/settings?thanks=1`.
3. On the server, set `TIP_JAR=on` and the links: `TIP_JAR_STRIPE_COFFEE=https://buy.stripe.com/…` and the same for the other tiers. A tier without a link doesn't show on the web.
