# Today in the date picker: a light circle

Before and after b8ee687 ("Date picker: today has a light circle…"). December 2026, today is the 28th, the set day the 18th. Made-up account and to-do.

- `side-by-side/`: before (main at b3b7a8a) and after, Mac, iPhone and web, Classic light and dark (Mac and iPhone in Notes light too).
- `today-is-set/`: after, with today itself the set day: the full circle.

How they were made, with nothing opening on the Mac's screen:

- Mac: the app's `MonthGrid` and `DayCell` drawn offscreen with `cacheDisplay`, in a throwaway tool built with the app's `Palette` and WxCore.
- iPhone: a simulator booted headless with `simctl`, the app's launch-time automation, `simctl io screenshot`.
- Web: headless Chrome against a test server.

Measured: today's circle is the set day's size and in the same place (Mac 23 pt, iPhone 42 pt, web 33 px), and its number is centred in it the same way as the set day's.
