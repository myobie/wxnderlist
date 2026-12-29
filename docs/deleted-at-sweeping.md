# deleted_at sweeping

Deleting something hides it everywhere at once. The row stays in the database with `deleted_at` set, so it can be brought back. **deleted_at sweeping** permanently deletes those rows later:

| What | When |
|---|---|
| A to-do, list, folder, note, comment, chat message, file… | 30 days after it was deleted |
| What only you had, after you delete your account | 7 days later |
| A list someone else was in too | 30 days, even if you delete your account |
| A block you removed (`blocks`, unblocking) | 30 days later. Deleting your account deletes your blocks at once, and others' blocks of you like an unblock |
| Reports | never stored: each is an email to `SUPPORT_EMAIL` |
| Used-up sign-in codes (they hold an email) | a day after they expire |
| An assistant's connection (`mcp_grants`), once it can no longer sign in; an app nobody connected for 90 days (`mcp_clients`) | the next night, even with sweeping off. Disconnecting, or deleting the agent or account, deletes it at once |
| A `wx login --agent` request (`agent_sign_ins`), 15 minutes after it was made. What it signed in stays | the next night, even with sweeping off |
| A phone's or Mac's push token (`push_devices`) | never swept: deleted at once with the sign-in that registered it (signing out, revoking the device, deleting the account), or when Apple says it's gone |

Until then a to-do, list or shared folder is in the Trash ([architecture.md](architecture.md#the-trash)), where its owner can also delete it for good at once: the same delete, done early (`Wx.Trash`). With sweeping off, the Trash keeps things and shows no days.

Sweeping takes the rows, their history, files' bytes and reminders. Only ids are kept, for a year, so a device that was offline can't bring something back.

**Files' bytes** can't go in the same transaction as their row, so their keys are written to `storage_deletions` in it, and a key goes once storage says the bytes are gone. What storage refused (or a restart interrupted) is tried again every night, even with sweeping off; the log says how many failed, and `Wx.Storage.Deletions.waiting()` how many wait and since when. A deleted account's picture goes the same way.

**What stays:** lists handed on when you delete your account, and what you wrote in them, with your name. Database backups keep a copy until they expire; that's separate.

`Wx.DeletedAtSweeper` runs once a night. It deletes only with `SWEEP_DELETED_AT=on`; otherwise it writes the counts to the log. To see the counts (on Fly): `fly machine exec <machine id> "/app/bin/wxnderlist rpc 'IO.inspect(Wx.DeletedAtSweeper.counts())'"`. What it sweeps can't be brought back.
