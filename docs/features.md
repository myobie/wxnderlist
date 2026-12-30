# Features

What Wxnderlist does, and where: on the Mac, the iPhone and iPad, and the web. "iPhone" means iPad too.

## Lists and folders

| Feature | Where | Notes |
|---|---|---|
| Inbox | Mac · iPhone · web | One per person. Quick captures land here. It can't be deleted or shared. |
| Lists | Mac · iPhone · web | Create, rename, delete (owner) or leave (members). Drag to order the sidebar, or "Sort Lists A–Z" once. |
| Private folders | Mac · iPhone · web | Group lists in your own sidebar. Drag a list onto another to make one. |
| Shared folders | Mac · iPhone · web · Android | Share a folder and every list in it. Its lists have the folder's members and one shared order, which anyone who can edit may change. A private folder can become shared; a shared one stays shared. Drag a list into or out of one (Mac, iPhone) or use Move to Shared Folder; both show who gains and loses access first. |
| On a phone | web | One thing at a time, as the iPhone app: the lists, then a list, then a to-do, with Back at the top (or a swipe). Which one shows comes from the address. Under 700 wide, or a phone on its side; up to 1023 wide, an open to-do takes the sidebar's place. What a right-click or the pointer shows elsewhere is in a ⋯. Rows and lists don't drag there: Sort and Sort Lists A–Z are in their menus. `AppLive.screen/2`, the end of `app.css`, `bin/web-phone-check`. |
| Install as an app | web | From the browser: Install in Chrome and Edge, Add to Dock in Safari on the Mac, Add to Home Screen on a phone. It opens in its own window, whose bar is in your theme's colour. It needs a connection, as the web app does. `manifest.webmanifest`, `theme_color.js`. |
| Shared with | Mac · iPhone · web | Two people before the count of a list or shared folder that other people are in. Agents don't count, and neither do invitations nobody answered. A list in a shared folder has no mark: the folder has it. The tooltip names up to three of them (Mac, web). A click opens the sharing sheet (Mac, iPhone). WxCore `ShareMark`, `Wx.ShareMark`, `fixtures/share_mark.json`. |
| Sidebar order | Mac · iPhone · web | Drag to reorder. Each person has their own. |
| Completed to-dos | Mac · iPhone · web | Collapsed at the bottom of each list, under a "Completed" heading with a chevron (right when hidden, down when shown) that shows or hides them: after the word on the iPhone and the web, at the row's right on the Mac. |
| List menu | Mac · iPhone | Each list's ⋯ menu (WxCore `ListMenu`): Group By, Sort By; Show History, Share… (not the Inbox); Copy Link, Copy as Text, Share as Text…; Delete List…, Leave List… or Leave Folder…, which ask first. The Mac's also has Open in New Window, Rename…, Duplicate and moving to a folder, and a right-click on a list in its sidebar has the same menu without Group By and Sort By. Show History opens a small panel. Smart lists that can be grouped have Group By alone. |
| Sort a list | Mac · iPhone · web | Everyone's shared manual order, or a sort only you see: alphabetical, recent (newest first), by due date (no date last), or your own manual order. |
| Duplicate a list | Mac · iPhone · web | For lists you reuse, like packing lists. Open to-dos, pages and links come along; files, comments and people don't. |

## Smart lists

| Feature | Where | Notes |
|---|---|---|
| Assigned to me | Mac · iPhone · web | Across all shared lists. |
| Starred | Mac · iPhone · web | Grouped by list. |
| Today | Mac · iPhone · web | Due today and overdue. |
| Tomorrow | Mac · iPhone · web | Due tomorrow in your time zone. A to-do added here is due tomorrow. ⌘5 on the Mac; `wx tomorrow`; MCP's `tasks`. |
| All | Mac · iPhone · web | Every open to-do, grouped by list. |
| Completed | Mac · iPhone · web | Most recent first. Its tags are filter pills, and it can be grouped (Group by, below). |
| Adding in a smart list | Mac · iPhone · web | What's typed is read as in a list: an address makes a link, `/page` a page, `/todo` keeps it a to-do. Whatever it is, it goes to the Inbox with what the smart list shows: due today in Today, tomorrow in Tomorrow, starred in Starred, yours in Assigned to me. WxCore `addItem`. |
| Agents | Mac · iPhone · web | Open to-dos assigned to agents, grouped by status: Working, Queued, Quiet (working, but nothing from the agent for 24 hours). One due on a later day is queued until that day, unless the agent is on it now. Shows your own agents, or everyone's on the lists you share. `wx agents`. WxCore `AgentWorkStatus`, `Wx.AgentWork`, `fixtures/grouping.json`. |
| Show, hide or auto | Mac · iPhone · web | For each smart list. Auto shows it only when it has something in it. |
| What a smart list shows | Mac · iPhone · web · Android | Each smart list is a search (Today is "Due today"), and can be changed: Edit What It Shows… (a right-click in the Mac's and the web's sidebar, or its pencil in the Mac's Settings ▸ Lists; its ⋯ or a long press on a phone) opens the list with its search in the search field, and the rows follow as you change it. Save keeps it, on all your devices; Use Default takes it back. Completed always shows completed items, and Agents what an agent has: all of yours, anyone's, or one agent. The iPhone, Android, the web, `wx` and the widgets follow the changed search, and say it in a line at the top of the list ("Shows: Due today, Me"). WxCore `ItemQuery`, `Wx.ItemQuery`, `fixtures/item_queries.json`; typing: WxCore `QueryTyping`, `Wx.QueryTyping`, `fixtures/query_typing.json`; a phone's open search: `QueryEdit`. |
| Filter pills | Mac · iPhone · web | Above a list or smart list (not Agents, whose row is its switcher), when there's something to filter: a pill per tag, then one per kind of item (To-dos, Pages, Links, each file type) where there are two or more. A picked pill stands alone after a round ×. A tag's kinds, or a kind's tags, narrow it once more: a tag and a kind are one pill cut in two, the first picked on the left, and a tap on a half takes it away. A pick moves the pills: one that stays changes its place, shape and colours together, one that would pass it fades out and in (`PillMoves`; `fixtures/pill_moves.json`). The × shows everything again. A pick whose items are gone falls away. The pick is per list and per smart list, for as long as the app or page is open. With a tag picked, a to-do or page added there gets the tag (not twice; a link doesn't, nor one added in Completed), so it stays in view. The pills count open items; in Completed, the completed ones. WxCore `ItemFilter.bar`, `ItemFilter.adding`, `Wx.Web.item_bar`; `fixtures/item_filters.json`. |
| Group by | Mac · iPhone · web | In every list and smart list but search: None, List (smart lists), Tag (a to-do with two tags is in both sections), Date, Date added, Person, Agent, Agent status. Completed has None, Date completed (Today, Yesterday, Previous 7 days, Previous 30 days, then months and years), List, Tag, Person and Agent. Picked from the list's ⋯ (Group By), or from the round button at the right end of the filter pills' row, when that row shows (tags, more than one kind of item, or Agents' switcher), with the pills scrolling under it and fading out before it (on the web they wrap). While the view is grouped, its icon is in the filter colour on a light tint of it. Its menu is the ⋯'s Group By. The choice is saved per list and per smart list, on all your devices. It's yours alone: other members of a shared list keep their own. None is a choice too, so Starred can stay without headings. Until you pick one, the view uses its default: List for Starred, All and Assigned, Agent status for Agents, Date for Today while something in it is overdue, and None for the rest. Dragging a to-do to another section changes it so it belongs there: the tag (No tag takes its tags away), the due date (Today, Tomorrow, No date), who it's assigned to, or its list. Nothing in Completed is dragged to another section. Overdue, Later, the date added, and an agent's Working, Queued and Quiet don't take one. Dragged within its own section, a to-do moves there, next to its neighbours, where the view is ordered by position: a list in the shared order or yours, Today and Tomorrow, and any smart list but Completed grouped by list. Starred, Assigned, All and Agents go list by list, in your sidebar's order, then in each list's shared order. WxCore `Grouping`, `GroupMoves`, `GroupPill`, `GroupReorder`, `Wx.Grouping`, `Wx.GroupReorder`, `fixtures/grouping.json`, `fixtures/group_moves.json`, `fixtures/group_reorder.json`. |
| Folding groups | Mac · iPhone · web · Android | A group's heading has Completed's chevron: a click or tap on the heading hides its rows, and another shows them. Each list or smart list, and each way of grouping it, has its own (WxCore `SectionFolds`). It isn't synced: the apps keep it on the device, the web until the page is reloaded. A search's headings fold on a phone, not on the Mac or the web. |
| Drop to apply | Mac · web | Drag onto Starred to star, onto Today or Tomorrow to set the due date. |

## To-dos

| Feature | Where | Notes |
|---|---|---|
| The add field | Mac · iPhone · web · Android | "Add a to-do, page, link, or file", at the top of every list. A setting adds to the top or bottom. Its + menu (or typing `/` first) has Page and files: Photo Library (photos and videos, several at once, in the order picked), Take Photo, Scan Document and Choose File on the iPhone; Choose File and Import from iPhone on the Mac; Photo, Take Photo (phones) and Choose File on the web. A mic types by voice: Apple's speech recognition on the iPhone, the system's dictation on the Mac. |
| Smart dates | Mac · iPhone · web · Android | "call mom tomorrow at 5pm" shows "Tomorrow at 5 PM" as a set chip, and adding it sets the due date, reminder and repeat, the words leaving the title (as Reminders does). Tapping the chip turns it off: the words stay and nothing is due; the … menu takes it back. Dates, weekdays, today and tomorrow are read in English and in your device's or browser's languages: German, French, Spanish, Italian, Dutch, Portuguese ("Do, 25. Dez", "demain"); times and repeats in English. A page or a link keeps its title as typed. A … menu beside the field has Today, Tomorrow, Star and Assign To. Siri, the CLI, MCP and mail-in read dates on their own. Can be turned off in Settings. |
| Hashtags | Mac · iPhone · web · Android | `#tags` in titles become links that search for the tag. |
| Star | Mac · iPhone · web | The one priority flag. |
| What a row shows | Mac · iPhone · web | Before the date: subtasks ("1/4"), comments, assignees, and who has the item open. Starred items have a ribbon at the row's end. |
| Due date | Mac · iPhone · web | A date without a time. Blue today, red overdue. In a row's menu: Due Today and, on the iPhone, Due Date…, which opens When over the list. |
| Reminder | Mac · iPhone · web | A date and time, for you only. A notification on your devices, and an email if you want it. |
| Repeat | Mac · iPhone · web | Daily, weekly, monthly, yearly, every N. Repeat ▸ Custom… sets every N days, weeks, months or years, and for weeks the weekdays ("Every week on Mon, Thu"; at least one stays on). Completing a to-do creates the next one, on the next chosen weekday. Quick add reads "every mon and thu"; the CLI and MCP take `week:mon,thu` or `week:2:mon,thu`. |
| Subtasks | Mac · iPhone · web | One level deep: title, checkbox, order. Tab nests a to-do under the one above on the web; "Make a To-Do" brings a subtask back. Completing the to-do leaves them as they are. |
| The page | Mac · iPhone · web | Every item opens as its page: the title, When and Who, then one page of writing with its subtasks, files and links in place, in the order you choose, then comments. A link shows its preview above the page, a file itself. "[ ] Book flights" and Return makes a subtask. Edits merge character by character, and people see each other typing. From the terminal: `wx page show`, `write`, `replace` and `edit`. See [architecture.md](architecture.md#page). |
| Mixed lists | Mac · iPhone · web | Lists hold pages, links and files beside to-dos. Type or paste an address at the start or end to add a link; start with `page:` or `/page` for a page (`page: Trip ideas; socks and a hat`: after the `;` is the page's text), or `/todo` for a to-do whatever follows (an address too); on the iPhone, `/` first shows these and the photo, scan and file choices, narrowing as you type (Return picks the first); on the Mac, `/` first opens the + menu; + ▸ Page puts `/page ` in the field, and nothing is made until Return; several lines make a page too, split at its first line; drop files to add them. `!` stars. Pills filter by kind (All · To-dos · Pages · Links…) when a list's open items are of two kinds or more. Only to-dos complete. A page's mark, where a to-do's box would be, is its title's line, then three lines that fill as the page grows: full at 50, 200 and 600 characters (fixtures/page_preview.json). |
| Moving on the page | Mac · iPhone | Drag a subtask, file or link to another line. On the Mac, ⌥⌘↑ and ⌥⌘↓ move the subtask the cursor is in a line up or down. On the iPhone, Move Up and Move Down in its menu (press and hold). |
| A page as Markdown | Mac · iPhone · web | Copy Page as Markdown, in the to-do's ⋯ menu when its page has something: headings, lists, quotes, bold, italic and code, subtasks as `[ ]` and `[x]`, links as their address, dividers as `---` (files are left out). Pasting several lines of Markdown on a page makes those blocks at the caret, with their subtasks and links; plain lines paste as they are. WxCore `PageText.markdown`, `PageKeys`; `Wx.PageBlocks.markdown/2`, `pasting/2`. |
| Lists within lists | Mac · iPhone · web · Android | In a bulleted or numbered list, Tab puts the item under the one above and Shift+Tab takes it back, for one item or every selected one. On a phone, Outdent and Indent are above the keyboard while you're in a list. |
| Selecting across a page | Mac · iPhone · web | On the Mac and the iPhone the page is one text: Select All takes all of it, and a selection runs across writing, subtasks, links, files and dividers. On the web, ⌘A in a block selects its words; ⌘A again, the whole page. Shift and the arrows at a block's edge, or a drag of the mouse past it, carry the selection on across blocks. Everywhere, Copy (⌘C) copies it as Markdown (the first and last blocks only as far as it goes); ⌘X cuts it; Backspace, Delete or typing take it all out at once, with the rows of the subtasks, links and files in it. `assets/js/page_select.js`, `Wx.PageKeys` (the rule of WxCore `PageKeys.deleting` and `PageFlat`; fixtures/page_selection.json). |
| Spelling on the page | Mac | Misspelled words are underlined as you write. Right-click one for suggestions, with Cut, Copy and Paste; on a subtask's words, what the subtask can do comes after Paste (on its box, only that). Check Spelling While Typing in that menu turns the underlines off for every page. |
| A link's menu on the page | Mac · iPhone · web · Android | Open, Copy Address, Edit Address… and Rename… (right-click on the Mac, press and hold on the iPhone, ⋯ on the web). A new address forgets what the old page said about itself and reads the new one. WxCore `editLinkAddress`. |
| Link previews | Mac · iPhone · web | A link shows its page's picture and title, read on each device (by the server, on the web), never synced. In a list, its row shows the page's picture, else the site's icon, else ↗. |
| Turn into a page or a to-do | Mac · iPhone · web | A to-do can become a page, and a page, link or file a to-do: "Turn Into Page" and "Turn Into To-Do" in a row's menu (right-click on the Mac and the web, press and hold on the iPhone) and in the detail's ⋯ menu. Its text, dates and comments stay. A page can't be completed, so a completed to-do doesn't offer it: reopen it first. WxCore `canTurnIntoPage`. |
| Links across lists | Mac · iPhone · web | "Link an Item" links two items, in the same list or another one you can see. Someone who can't see the other list sees "An item in a list you can't see", never its title. The other item shows "Linked from <item> in <list>" to people who can see that list. See [architecture.md](architecture.md#item_link). |
| Files | Mac · iPhone · Android · web | Attach from disk, camera or share sheet. Pictures have thumbnails; Quick Look on the Mac and iPhone. Download in an item's ⋯ (Download All when it has several files): on the Mac, copies in Downloads (right-click a file for only that one); on the iPhone, iOS then asks where they go; on Android, in the phone's Downloads folder; on the web, when there are several. |
| Comments | Mac · iPhone · web · Android | On each item, with unread badges. You can edit your own. Write `@John` to get John's attention: typing `@` offers the list's people, ↑ and ↓ choose (Mac, web), and Return or Tab takes the name. |
| Chat in a list | Mac · iPhone · iPad · web · `wx` | On a server with `LIST_CHAT=on`. Everyone on a list can talk about it: click or tap the list's people. Yours are on the right, everyone else's beside their face; pointing at a message (a tap on the iPhone) shows who wrote it and when. `@` names a person or an agent, or links one of the list's to-dos. While the chat is closed, a new message shows for 8 seconds beside the people (over the add field on the iPhone, under them on the web on a phone), then only its face and how many are unread. Chat in the add field's + menu, or a name first, writes a message from the list. In your message's menu (a right-click, or ⋯ beside it on the web; a long press on a phone), Edit puts its words in the message box to change and save, and Delete Message deletes it. Someone who can only view reads along. |
| Assign | Mac · iPhone · web · Android | To one member of a shared list, or an agent. In a list with no agents, it offers yours ("Add Robin…"), or making one, and so does typing @ in a comment. It asks before the agent is added. WxCore `AgentOffer`, `Wx.AgentOffers`, `fixtures/agent_offers.json`. |
| Move | Mac · iPhone · web | Drag onto a list in the sidebar, or from the detail. It stays the same to-do, with its comments and links. |
| Reorder | Mac · iPhone · web | Drag. |
| A row's menu | Mac · iPhone · web · Android | Right-click a row (press and hold on a phone): Complete, Star, Turn Into Page or To-Do, Due Today, Due Tomorrow, Remove Due Date, Copy Link, Delete. The Mac's also has Assign To and Copy, and Android's Due Date… and Assign To…. Move to List (Mac, iPhone, Android) has the lists as the sidebar does, in their folders. |
| Select several | Mac · web | Shift- and ⌘-click, then complete, star, move, date or delete together. |
| Complete | Mac · iPhone · web | Checkbox and a sound. |
| Delete with undo | Mac · iPhone · web · Android | A small Undo at the bottom for 6 seconds (`Toast` in WxCore, `Wx.Toast`). On the iPhone and the web, completing has one too. Several soon after each other: one Undo for all on the iPhone and the web; on the Mac, Undo takes back the last one. On the web, ⌘⌫ (Ctrl+Backspace) asks in place first. |
| Where a moved to-do went | Mac · iPhone · web · Android | Moving to-dos to another list shows "Moved to Groceries" at the bottom for 6 seconds. A click or tap goes to that list with the to-do open (several: the list, and on the Mac they're selected). It isn't shown when that list is open beside this one. |
| Who did what | Mac · iPhone · web | Who created it and when, who completed it. |
| History | Mac · iPhone · web | What changed in a to-do or list, who changed it and when, drawn like Activity. Each change but the newest (how things are now) has Restore and, in a list's history, List to here: the card's right-click menu (Mac), press and hold (iPhone), on hover (web). |
| Copy as text | Mac · iPhone · web | Copy to-dos as plain text. |
| Lists side by side | Mac · web | Shift-click a list in the sidebar (on the Mac, ⌘-click too) to open it beside the one that's open, up to twelve; one more takes the last one's place. ⌥-click a folder (or Open Lists Side by Side in its menu) to open its lists instead. Shift-click it again, or Close in its ⋯ menu, to close it; a plain click shows only that list. Right-click a list for Open Beside, Show Only This and Close. Drag to-dos from one list to a place in another; dropped on Today, Tomorrow, Starred or Assigned to me, they stay in their list and change to belong there. An open to-do is beside the list it's in. Esc closes the to-do, then the last list. They share the window's room; when that would make them too narrow, the row scrolls sideways and always comes to rest with a list at the left edge. The Mac opens with the same lists again; on the web they're in the address. WxCore `OpenLists`, `Wx.OpenLists`, `fixtures/open_lists.json`. |
| List and to-do side by side | Mac · iPad · iPhone that folds · web | The iPad has the Mac's three panes: the lists, the list with most of the room, and the open to-do; tap the open to-do's row again, or the empty space below the rows, or swipe it to the right, to close it. Where all three don't fit, the lists slide over the rest. While you write in the to-do, it's wider, in the middle of the screen. The iPad opens on the list you last had open, or the Inbox the first time. On an iPhone that folds, opened out: the list in the left half and the open to-do in the right one, with the fold between them. Closed, or turned so it's taller than wide, it works like any iPhone. |
| Search and switch lists | iPhone | Pull a list down from its top, or by its small title once it's scrolled: it shrinks into a card, with Search and New to-do, New page, New list and Dark (or Light) above it, and the other lists at hand beside it. Pulling also fetches what's new. Swipe between the cards, or use the dots; tap one or drag it up to open it, × takes it out. After the last one, All lists has every list, smart list and folder: tap a row to put that list at hand or take it out. Those at hand have a filled circle with a check; the others an empty one, and are dimmer. Pull down again, or tap the field, to search and run commands as in the command bar; a list opened there comes after the one you were in. Lists you open are at hand too, up to twelve; then the one not used for longest makes way. They're kept on the iPhone, not synced. VoiceOver has it as an action on the list's name. |
| Command bar | Mac · iPad · web | ⌘K, or on the iPad the magnifying glass under the lists: every action on the selected item, a new page, sound, themes. Move to… and Add to… have the lists in their folders. Type to filter; Return runs. ⌥Return on a list or an item opens it as a column beside what's open (Mac, web). |
| Copy Link | Mac · iPhone · web · `wx` · MCP | Copies `wx://task/<id>` (the web copies its own `https://…/app/tasks/<id>`). It opens the to-do on the Mac and iPhone. Every `wx` command and MCP tool that takes a to-do accepts the link, the web address or the id. A list's menus have it too: `wx://list/<id>` (the web: `https://…/app/lists/<id>`), which opens the list for people who are on it. It's no invitation: an invite link is in Share…. |

## Sharing

| Feature | Where | Notes |
|---|---|---|
| Share a list or folder | Mac · iPhone · web | Invite by email. The invitation is a row in the sidebar that says who asked, with Accept and Decline. An address with no account is emailed a link of its own instead: it works once, for 30 days, and joins with the role asked for (`Wx.InviteLinks.or_email/4`; limits in docs/limits.md). Opened signed out while that address still has no account, its page makes the account for it, signs in and joins, without asking for the address again. Until it's used, the sharing sheet lists it under Waiting to Join, where whoever sent it, owners and admins can cancel it. Someone who blocked you gets the same answer and no email, and their invitation waits like any other. Not on a self-hosted server. |
| Roles | Mac · iPhone · web | Owner, Can edit and invite (admin), Can edit (editor), Can comment (commenter), Can view (viewer). What each may do is in [architecture.md](architecture.md#permissions) (`Wx.Permissions`, WxCore's `Roles`, `fixtures/roles.json`). |
| Members | Mac · iPhone · web · Android | The sharing sheet (WxCore's `SharingSheet`, `fixtures/sharing_sheet.json`) lists people, agents and invitations. Owners and admins change roles and remove people; others see who can invite, and Leave…. Invite People takes several names or addresses, and suggests your agents and people you share with. Owners can Stop Sharing…: everyone else leaves and the invite link turns off. A list in a shared folder shows the folder's people. |
| Invite links | Mac · iPhone · web · Android | An owner or admin presses Make Link (until then only people you invite can join), picks what people who join can do (edit, comment or view, never admin), then copies, shares, resets or turns off the link. It turns off when someone is removed, or stops being an owner or admin, since they may have a copy; make a new one to keep using a link. Whoever opens it signs in and joins. The person who made the link is told. |
| Who's here | Mac · iPhone · web | Who has the list open, and which item: a to-do someone else has open shows a capsule with a pair of eyes and their avatars, who on hover. The avatars come in first and the eyes open; the eyes glance and blink now and then while they're there; leaving, the eyes close first. Short of room the avatars go first, then the eyes. With Reduce Motion it fades instead of moving, and the eyes stay still. |
| Activity | Mac · iPhone · web | The bell: added, completed, commented, mentioned you, assigned you, joined, invited you, with an unread count. The same person doing the same thing in the same list within 10 minutes is one event. Opening Activity, or the to-do itself, marks it seen; dragged into a window of its own (Mac), it's seen while the window shows and Wx is in front. A click in it brings the main window forward. Comments seen there aren't unread on their to-dos either. Only the bell shows what's new; events have no dots. Mark All as Read and Notification Settings are in the ⋯ menu (Mac), a long press on the title (iPhone) or at the end (web). `ActivityFeed` in WxCore, `Wx.ActivityFeed`, `fixtures/activity_feed.json`. |
| Notifications | Mac · iPhone | Pushes for invitations, assignments, comments, mentions and joins, when the server has them set up ([push.md](push.md)). Reminders ring on the device itself. |
| Email | Mac · iPhone · web | The same events, for people without a device that gets pushes; invitations are always emailed. |
| Notification settings | Mac · iPhone · web | Email on or off, and separately reminders, comments and mentions, and activity in shared lists. |
| Report and block | Mac · iPhone · web · Android | Block a person; report an invitation, a comment, a chat message or a person. |

### Report and block

**Blocking.** While you block someone:

- Their invitations to lists and shared folders never reach you, nor do their agents'. You can still join by an invite link.
- Invitations from them that were waiting are declined (`Wx.Memberships.delete/3`, `Wx.Folders.delete_membership/3`). Unblocking doesn't bring them back.
- Their agent can't make a list for you (`Wx.Agents.make_list_for/3`).
- Lists you already share stay, with what they wrote in them, and their comments and mentions there still notify you. Leave the list to get away from them.

**What a blocked person sees.** Nothing that says so. Inviting you answers the same as an address with no account: 404 `not_found`, the same body (`Wx.Blocks.may_invite/2`, after the "already a member" check). Invitations the block declined look like any decline.

**Storage and sync.** A block is one of the blocker's own rows, in `blocks` (`Wx.Block`). It syncs like a setting: a change bumps only the blocker's user and root. On the wire it carries `blocked_name` and `blocked_email`, filled in when it's read, because the two people may share nothing any more.

- Routes: `GET /blocks`, `POST /blocks {id, blocked_user_id}` and `DELETE /blocks/:id {revision}`. Sending the same id again, or blocking someone already blocked, answers with the existing block.
- `blocks` is part of GET /root's `personal` fingerprint, so a walk fetches GET /blocks only when they changed. A live `block` object makes the app walk.
- WxCore keeps a copy in a local `blocks` table (`BlockRecord`, Blocks.swift): `Store.blocks()`, `Store.isBlocked(_:)`, `SyncEngine.block(userID:)`, `unblock(_:)` and `report(_:note:alsoBlock:)`. The last three need a connection and are never queued. A server without blocks answers `no_route`; the app then keeps what it has.
- At most 1,000 blocks a person ([limits.md](limits.md)). Unblocking soft-deletes the row; deleted_at sweeping deletes it 30 days later.
- Deleting an account deletes its own blocks at once. Other people's blocks of it are removed like an unblock, so their devices hear of it (`Wx.Blocks.forget_account/1`).

**Reporting.** `POST /reports` takes `kind` and an id:

- `invitation`, with `list_membership_id` or `folder_membership_id` (your own invitation);
- `comment`, with `comment_id` (one you can read);
- `message`, with `message_id` (one in a list's chat you can read);
- `person`, with `user_id` (someone you share a list or folder with, or have blocked).

It also takes a `note` (up to 2,000 characters) and `block: true` (with a `block_id`), which blocks the person reported; for an invitation, whoever sent it. You can't report yourself.

A report is an email to the server's `SUPPORT_EMAIL`. It says who reported (the reply-to is them); who was reported (name, email, id, and whether it's a person or an agent, and whose); the list or folder's name, or the comment's text and its to-do, or the chat message's text and its list; when it was sent or written, and when it was reported; and the note. Nothing is stored. Without `SUPPORT_EMAIL`, a report is only logged, by kind and ids. The reply's `sent` says which happened. Reports are rate-limited: 20 an hour per person, 60 per network.

**Where it is.** "Report or Block…" is on an invitation, on a person in the sharing sheet (never yourself), and as "Report Comment…" on someone else's comment (right-click, or press and hold on the iPhone). The dialog has a note, "Also block …", Report, and Block without reporting. Settings ▸ Account ▸ Blocked People (there once you've blocked someone) lists who you've blocked, with Unblock. The web's dialog is `WxWeb.Reporting`; the Mac and iPhone draw WxCore's `ReportPrompt` and `BlockedPeople`. `wx` and MCP have no commands for it.

## Agents and automation

| Feature | Where | Notes |
|---|---|---|
| `wx` and local MCP | Mac · Linux | A command line, and an MCP server for agents on your computer (`wx mcp`). Works offline. |
| Remote MCP | Mac · iPhone · web | [One public URL, with OAuth](mcp-oauth.md). An assistant connects as you or as an agent, with Read, Write and Sharing allowed separately. Disconnect it in Settings ▸ Agents. |
| Agents as list members | Mac · iPhone · web | An agent is a member with a role and its own name. Assign it to-dos or mention it; it answers in comments. Anyone who can edit a list can add their own agent. It leaves when they do. You bring the agent: Claude, ChatGPT or another. See [your-claude.md](your-claude.md). |
| Your agents | Mac · iPhone · web · Android · `wx` | Settings ▸ Agents: add or rename one, choose whose work it takes (yours, or anyone's in its lists), copy its setup prompt (its page says when it has connected), add it to lists and folders or take it off them, delete it. WxCore `AgentsPane`, `WxWeb.AgentsPane`, `fixtures/agent-page.json`. |
| Work queue | API · `wx` · MCP | What's waiting for an agent: assigned, or a comment or chat message asking it, not yet answered. A claim means only one runner starts each item. `/agents/:id/work_queue`, `wx agent queue`, the `work_queue` and `claim` tools. |
| Agent status on rows | Mac · iPhone · web | Waiting, then working. Its eyes move for 10 minutes after its latest comment, link or subtask. |
| Wxnderlist in the chat | Claude, ChatGPT | Lists, to-dos and the work queue drawn in the conversation, with checkboxes that work. See [mcp-apps.md](mcp-apps.md). |
| Shortcuts, Siri | Mac · iPhone | Add a to-do from Shortcuts, Siri and Spotlight. |

## Find

| Feature | Where | Notes |
|---|---|---|
| Search | Mac · iPhone · web · Android | Titles, pages, subtasks and comments on the device; titles, pages and comments on the web. |
| Search with pills | Mac · iPhone · web · Android | A search has a field where lists have the add field: Search in the sidebar on the Mac and the web; on a phone, what's typed in the lists' search field is offered as pills, and taking one (or Show All Results) opens the search. Words find as you type, and what you type is offered as pills: Me, a person, a due date, Starred, Completed, a kind, a `#tag`, a list. Return, a click or a tap takes one; × or Backspace takes it out. Everything has to match. WxCore `ItemQuery`, `QueryWords`; `fixtures/item_queries.json`. |
| Saved searches | Mac · iPhone · web · Android | Save Search (in the ⋯ on a phone) puts it under the smart lists, with a count. Open it to change what it looks for, then Save. Rename or delete it with a right-click, a long press or its ⋯, on the Mac in Settings ▸ Lists too; an emoji first is its icon, as with a list. Synced. On the Mac, new ones can be started from Settings too. |
| Tag search | Mac · iPhone · web · Android | Tap a `#tag`. |
| Spotlight | Mac · iPhone | Find to-dos from the system's search. |
| App badge | Mac · iPhone (set on the web too) | Off unless you turn it on: overdue and today, or the Inbox. |

## Look and settings

| Feature | Where | Notes |
|---|---|---|
| Themes | Mac · iPhone · web | Eight, each with light and dark colours, a font and a sound. Follows the system's appearance, or always light or dark. Synced for each person. |
| App icon | Mac · iPhone | One for each theme, under the themes in Settings. It matches the theme until you pick one. Kept on each device. On the iPhone it changes when you pick a theme or an icon there. |
| Sounds | Mac · iPhone · web | On or off. |
| Keyboard shortcuts | Mac · web · iPad with a keyboard | Listed in Settings. On the Mac, the menu bar's To-Do menu has everything a row's right-click menu has, for the selection (Assign To, Move to List and Search Tag included); Move… (⌘⇧M) picks the list by typing its name, Copy Link is ⌘⌃C. |
| Start week on | Mac · iPhone · web | Monday, Sunday or Saturday, in the calendars. Other date formats follow the system. |

The apps are in English.

## Capture

| Feature | Where | Notes |
|---|---|---|
| Share sheet | Mac · iPhone · Android | Into a list you choose; on Android, the Inbox. |
| Widgets | Mac · iPhone · Android | Today and List (tick to complete): editing either one picks what it shows, a smart list (Today, Tomorrow, Starred, Assigned to me, Agents, All) or a list. On the iPhone, Today is on the Lock Screen too. Add a To-Do, also in Control Center (Quick Settings on Android). WxCore `WidgetSnapshot` and `WidgetFace`, `ios/Widget`, [android.md](android.md). |
| Browser extension | Chrome · Safari | Add the current page as a to-do ([extension/README.md](../extension/README.md)). |
| Email to a to-do | `wx mail-url` | A private address for a mail service's webhook: each email becomes a to-do in your Inbox (`Wx.MailIn`). |
| Calendar feed | Mac · iPhone · web | Due dates as a read-only calendar subscription. |

## Account and data

| Feature | Where | Notes |
|---|---|---|
| Sign in | Mac · iPhone · web · `wx` | Email codes and links, or Sign in with Apple. No passwords. The sign-in screens show only what the chosen server has. On our own server they link to the Terms and the Privacy Policy, which are also in Settings ▸ Support (iPhone), the Help menu (Mac) and Settings ▸ Account (web). |
| Sign-in links | Mac · iPhone · web · `wx` | The link's page signs in in the app or in the browser. The app asks first, with the server and the email. If it's signed in to another account, it sends that account's changes before it switches. |
| Add a device | Mac · iPhone · web · Android | Settings ▸ Account: a QR code and a link that sign in on another device, and a code for one without a camera. They can be used once and expire after 15 minutes. |
| Without an account | Mac · iPhone | Try it first, add an email later, when the server allows it ([guests.md](guests.md)). |
| People on your own server | web | Settings ▸ People, for the admins of a [self-hosted server](self-hosting.md#people): add and remove people, make sign-in links, choose who's an admin. Settings ▸ This Server says how the server is doing. |
| Signing in with OIDC (beta) | web, self-hosted servers | With the server's own provider (Pocket ID, Authelia…), when it has one. Link or unlink it in Settings ▸ Account. The apps sign in with Add a Device; the sidebar offers it. |
| Profile | Mac · iPhone · web · Android | Name, picture, and up to ten emails, each of which signs in and receives invitations. Link an Apple ID from Settings in the apps; unlink it on the web. |
| Offline | Mac · iPhone · `wx` | Everything works offline and syncs later. Other people's changes arrive live. The web needs a connection. |
| Export | Mac · iPhone · web | All your data as JSON. |
| Backup | Mac · iPhone · web · `wx` | Everything, files included, as a `.wxbackup` file. Restore it on any Wxnderlist server with Import. |
| Import | Mac · iPhone · web | A Wxnderlist backup, Todoist, TickTick, Things, Wunderlist; Apple Reminders on the Mac. |
| Import from Microsoft To Do | web; the apps open it in the browser | Settings ▸ Account ▸ Import…, or `/import/microsoft`: sign in with Microsoft (read-only), choose lists, with completed to-dos or without. Brings to-dos, steps, notes, due dates, reminders, stars, repeats, categories (as #tags), linked items and files; the built-in Tasks list goes into the Inbox. Afterwards it says what was left out or changed: "the second Tuesday" becomes monthly on the date, and a repeat's end goes. Flagged emails, My Day, groups of lists, colours and icons, their own order, formatting in notes and who a to-do is assigned to don't come over (the page says so before signing in), and a shared list comes over as your own copy. Microsoft's sign-in is kept in memory and dropped when the import ends (`Wx.Import.MicrosoftRun`). Only on servers set up for it (docs/self-hosting.md). |
| Delete account | Mac · iPhone · web | Permanent. |
| Diagnostic report | Mac · iPhone | Sends facts about your copy of the app, shown to you first ([diagnostics.md](diagnostics.md)). |
| Support Us | Mac · iPhone · web | In Settings: tips, when the server turns them on, where to get Wxnderlist for your other devices, and who makes it. Without tips it's called Other Devices ([tip-jar.md](tip-jar.md)). |
