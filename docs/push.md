# Push notifications

Wxnderlist tells you about things that happen in shared lists: an invitation, a to-do
assigned to you, a comment on a to-do of yours, an @mention, an agent answering you in
a list's chat, someone joining by your invite link. `Wx.Notify` decides who to tell after every write; this is how
it reaches you.

## Push or email

- **You have a device that takes pushes** (an iPhone or Mac app signed in on a
  server with APNs set up): a push, to every one of your devices, and no email.
- **No such device**: an email, when none of your apps is connected.
- **Invitations** are always emailed too (you can't see one otherwise).
- **Reminders are never pushed.** Each device rings its own, from the synced
  reminder rows (local notifications), even offline. Pushing them too would ring twice.
  A reminder's notification has Snooze buttons (10 minutes, an hour, tomorrow at 09:00; WxCore's
  `Snooze`). A snooze syncs (`snoozed_until`), so every device rings again then.
- `notify_reminders`, `notify_comments` and `notify_activity` turn a kind off for
  push and email alike. `email_notifications` is email's own switch.
- Agents and guests get no pushes.

## When it pushes

Every time, even with the app open, because what happened may be somewhere you
aren't looking (the iPhone shows the banner over the app).

## Devices

`push_devices`: one per sign-in (`api_token_id`), deleted with it, so signing out,
revoking a device in Settings or deleting your account drops it. A token belongs
to one sign-in only (a phone signed in as someone else moves it). At most 20 a
person (docs/limits.md). APNs answering 410 or BadDeviceToken deletes it.

Apps register over the socket: `"push_device"` with `token`, `platform` (`ios`,
`macos`), `environment` and `bundle_id` (the token in hex, anything else is refused); `"push_device_remove"` forgets it.
`"in_use"`, which older apps send, is answered and ignored. The
join reply says `%{push: true}` when the server sends pushes, so an app only asks
for a token when it will be used.

In the apps, WxCore's `SocketTransport` holds the device (`registerPush`,
`onPushOn`) and registers it again on every fresh connection.
`PushDevice.environment(profile:)` is tested in `PushTests`.
A build signed without the push entitlement (`SIGN=local`) gets no token, and Settings
says "Not available in this build". When Apple refuses a token for another reason it
says "Couldn't turn on", with a button to try again (`PushSetting`).
A tap on a push opens the to-do (or its list, if the to-do hasn't synced yet). One about a
list's chat has a `list_id` and no `task_id`, and opens the chat (`TappedNotification` in WxCore).
While that chat is in front of you no banner shows, and reading it takes its pushes out of
Notification Center.
With its list in front of you and its chat closed, a message you get a push for shows the banner and
no preview in the list, only the number goes up. Where notifications are off, the preview shows it
(`PushSetting.shows`, `Store.chatGlance(notified:)`).

**Environment** comes from how the app was signed, not `#if DEBUG`: a
development-signed build (Xcode, or `make ios-device` onto a phone, even a Release
build) has `aps-environment` `development` in its embedded profile and gets
sandbox tokens; TestFlight, the App Store and the Developer ID Mac download are
`production`. The server sends to the matching APNs host.

**Topic** is the device's own bundle id when it's ours (`APNS_TOPIC`, or it plus
a suffix such as `.dev`), else `APNS_TOPIC`.

## What a push says

A title and body (the same words as the email, shorter), the to-do and list it's
about (a tap opens the to-do), `thread-id` per list and a collapse id per to-do,
so a busy to-do shows one notification. A message in a list's chat (`chat_mentioned`,
`chat_answered`) has the list and no to-do; a list's chat shows one notification too.
Only a mention and an agent's answer to you are told; other messages show in the app. No badge: each app works out its own.

## Setting it up

Optional. Without these the server sends no pushes, and people get emails.

| Secret | What |
|---|---|
| `APNS_KEY` | The APNs key (`AuthKey_<KeyID>.p8`) as text; or `APNS_KEY_PATH`, a file |
| `APNS_KEY_ID` | Its key id |
| `APNS_TEAM_ID` | The Apple team id (`DEVELOPMENT_TEAM` in `Signing.local.xcconfig`) |
| `APNS_TOPIC` | The apps' bundle id (`WX_BUNDLE_ID` in `Signing.local.xcconfig`) |

The key comes from developer.apple.com (Keys, Apple Push Notifications service,
Sandbox & Production); the app id needs Push Notifications ticked.

## Code

`Wx.Push` (devices, deciding, the job, the words), `Wx.Push.APNs` and
`Wx.Push.JWT` (ES256 provider tokens with nothing but `:crypto`), `WxWeb.UserChannel`
(`push_device`), `Wx.Notify` (asks `Wx.Push.deliver/3` first). Tests:
`test/wx/push_test.exs` (a fake sender, `Wx.Push.Fake`) and the user channel's.
