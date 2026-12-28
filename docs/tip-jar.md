# Tips: Settings ▸ Support Us

A page in Settings with a thank-you, four tips for whoever runs the server, where to get Wxnderlist for your other devices, and who makes it. A tip buys nothing and unlocks nothing. Tips are off unless the server turns them on; without them the page is called Other Devices and leaves them out.

## Where tips show

| Place | How you pay | Notes |
|---|---|---|
| iPhone, iPad | Apple in-app purchase (consumable, "tip" products) | Apple requires its own payments for digital tips in App Store apps. |
| Mac app from the website | Stripe Payment Links, in the browser | Only the tiers with a link. |
| Mac app from the App Store | Apple in-app purchase | It's the one with the App Store's receipt in it (`_MASReceipt`). |
| Web | Stripe Payment Links | Links to Stripe's own checkout page; the server never sees card details. |

They show when the server says so (`GET /tip_jar`). Apple's also need the App Store to sell the products, so on the iPhone only App Store and TestFlight builds show them. Stripe's need at least one link.

How far a tip is, and what the page says about it, is WxCore's `TipProgress`. The words are in `fixtures/tip_jar.json`.

## Your other devices

`fixtures/other_devices.json`: the App Store, the Mac download and the Android beta; the web is the server you're signed in to. The iPhone and iPad share a link, the Mac and the web show a QR code and buttons. Apps from the App Store don't name Android (Apple's App Review guideline 2.3.10). `Wx.OtherDevices`, WxCore's `OtherDevice`.

Who makes it is `fixtures/makers.json`, the same as at the bottom of the website. The pictures are in `apple/People.xcassets` and `server/priv/static/images/people`.

## Tiers

Four, the same everywhere (`fixtures/tip_jar.json`): a cookie, a coffee, a lunch, a big thank-you. Prices are set in App Store Connect and in Stripe. The fixture's US prices only show until the store answers.

App Store product ids are the app's bundle id plus `.tip.<tier>` (for example `<bundle id>.tip.coffee`), read from the built app.

## What the server does

- `GET /tip_jar` (API) and the web Settings page read the same config: whether it's on, and the Stripe link for each tier (`web`).
- After paying on Stripe, the link sends you back to `/app/settings?thanks=1`, which opens Settings ▸ Support Us and says thank you. The server stores nothing about tips. Apple and Stripe keep the receipts.

## Turning it on

1. For your own builds of the apps, make four consumable in-app purchases in App Store Connect, with the product ids above.
2. In Stripe, make a Payment Link for each tier, set to redirect after payment to `https://<server>/app/settings?thanks=1`.
3. On the server, set `TIP_JAR=on` and the links: `TIP_JAR_STRIPE_COFFEE=https://buy.stripe.com/…` and the same for the other tiers. A tier without a link doesn't show on the web or in the Mac app from the website.
