# Data model

Every table in `server/priv/repo/migrations/`, how they relate, and how revisions move. The design is in [architecture.md](../architecture.md) (Entity tables, Revision propagation).

## Tables

```mermaid
erDiagram
  roots ||--|| users : "users.root_id (FK, unique)"
  users ||--o{ api_tokens : "user_id (FK)"
  users ||--o{ list_memberships : "user_id (no FK)"
  users ||--o{ folder_memberships : "user_id (no FK)"
  users ||--o{ private_folders : "user_id (no FK)"
  users ||--o{ settings : "user_id (no FK)"
  users ||--o{ list_preferences : "user_id (no FK)"
  users ||--o{ reminders : "user_id (no FK)"
  users ||--o{ read_markers : "user_id (no FK)"
  users ||--o{ blocks : "user_id, blocked_user_id (no FK)"
  users |o--o{ users : "owner_id (agents, no FK)"
  lists ||--o{ list_memberships : "list_id (FK)"
  private_folders |o--o{ list_memberships : "private_folder_id (FK)"
  shared_folders |o--o{ lists : "shared_folder_id (FK)"
  shared_folders ||--o{ folder_memberships : "shared_folder_id (FK)"
  lists ||--o{ tasks : "list_id (FK)"
  lists ||--o{ list_preferences : "list_id (FK)"
  tasks ||--o{ notes : "task_id (FK)"
  tasks ||--o{ comments : "task_id (FK)"
  tasks ||--o{ files : "task_id (FK)"
  tasks ||--o{ subtasks : "task_id (FK)"
  tasks ||--o{ item_links : "task_id, other_task_id (FK)"
  tasks ||--o| pages : "task_id (FK, one live per to-do)"
  lists ||--o{ notes : "list_id copied down (FK)"
  lists ||--o{ comments : "list_id (FK)"
  lists ||--o{ messages : "list_id (FK)"
  lists ||--o{ files : "list_id (FK)"
  lists ||--o{ subtasks : "list_id (FK)"
  lists ||--o{ item_links : "list_id (FK)"
  lists ||--o{ pages : "list_id (FK)"
  tasks ||--o{ links : "task_id (FK)"
  lists ||--o{ links : "list_id (FK)"
  tasks ||--o{ reminders : "task_id (FK)"
  tasks ||--o{ read_markers : "task_id (FK)"
  lists |o--o{ invite_links : "list_id (FK)"
  shared_folders |o--o{ invite_links : "shared_folder_id (FK)"

  roots {
    uuid id PK
    bigint revision
  }
  users {
    uuid id PK
    uuid root_id FK
    text name
    text email "unique lower(email)"
    string kind "person or agent"
    uuid owner_id
    string apple_sub "unique"
    string oidc_issuer "unique with oidc_sub; self-hosted (Wx.OIDC)"
    string oidc_sub
    string avatar_key
    bool server_admin "self-hosted servers, not synced"
  }
  lists {
    uuid id PK
    text title
    text position "COLLATE C"
    bool is_inbox
    bool mixed
    uuid shared_folder_id FK
  }
  list_memberships {
    uuid id PK
    uuid user_id
    uuid list_id FK
    text role
    text status
    text invited_email "until accepted, never synced"
    bool can_invite
    text sidebar_position "COLLATE C, personal"
    uuid private_folder_id FK "personal"
  }
  private_folders {
    uuid id PK
    uuid user_id
    text title
    text sidebar_position
  }
  shared_folders {
    uuid id PK
    text title
  }
  folder_memberships {
    uuid id PK
    uuid user_id
    uuid shared_folder_id FK
    text role
    text status
    text invited_email "until accepted, never synced"
    text sidebar_position "personal"
  }
  tasks {
    uuid id PK
    uuid list_id FK
    text title
    text position "COLLATE C"
    text kind "todo page link file"
    bool completed
    date due_date
    uuid next_occurrence_id
    uuid assignee_id
  }
  notes {
    uuid id PK
    bytea body "Automerge, never parsed"
    text plain_text "projection"
  }
  comments {
    uuid id PK
    uuid author_id
    text text
  }
  messages {
    uuid id PK
    uuid author_id
    text text
  }
  files {
    uuid id PK
    text storage_key
    text state "pending or ready"
  }
  subtasks {
    uuid id PK
    text title
    text position "COLLATE C"
  }
  item_links {
    uuid id PK
    uuid other_task_id FK
    uuid other_list_id "no FK, where the other item was when linked"
  }
  links {
    uuid id PK
    text url
    text title
  }
  pages {
    uuid id PK
    bytea body "Automerge, never parsed"
    text plain_text "projection"
  }
  settings {
    uuid id PK
    text key "unique per user, live"
    text value
  }
  list_preferences {
    uuid id PK
    text sort
    uuid_array manual_order
    text group_by "null: the default"
  }
  reminders {
    uuid id PK
    timestamptz remind_at
    timestamptz snoozed_until
  }
  read_markers {
    uuid id PK
    uuid read_through_id
  }
  blocks {
    uuid id PK
    uuid user_id
    uuid blocked_user_id
  }
  api_tokens {
    uuid id PK
    bytea token_hash "unique"
    timestamptz last_used_at
  }
  invite_links {
    uuid id PK
    bytea token_hash "unique"
    bytea token_secret "encrypted, to copy it again"
    text role
    timestamptz revoked_at
  }
```

Every synced table (all of the above except `api_tokens` and `invite_links`) also has `revision bigint NOT NULL DEFAULT 1`, `deleted_at`, `created_at`, `updated_at`, and most have `created_by_id` (no FK). `tasks`, `lists` and `shared_folders` also have `deleted_by_id`: who deleted it, for the Trash.

### Tables outside the tree (no revision, never walked)

| Table | Schema | What | Keys |
|---|---|---|---|
| `api_tokens` | `Wx.ApiToken` (`lib/wx/schema.ex`) | Device tokens, SHA-256 hashed, with a device name, `last_used_at` and the app's own `device_id` (one sign-in per person and device) | `user_id` FK to users |
| `user_emails` | `Wx.UserEmail` | Every email of an account; each signs in | `user_id` |
| `account_deletion_requests` | `Wx.AccountDeletion` | The code that confirms deleting an account, hashed | `user_id` |
| `push_devices` | `Wx.PushDevice` | Devices that get pushes, one per sign-in | `user_id`, `api_token_id` |
| `mcp_clients`, `mcp_grants`, `mcp_refresh_tokens` | `Wx.MCP.Client`, `.Grant`, `.RefreshToken` | Assistants connected with OAuth: the app, what it may do and as whom, its tokens (hashed) | `owner_id`, `actor_id` |
| `agent_claims` | `Wx.AgentWork.Claim` | Which runner took an item from an agent's work queue | `agent_id`, `task_id` |
| `agent_sign_ins` | `Wx.AgentSignIn.Request` (`lib/wx/agent_sign_in.ex`) | `wx login --agent` waiting to be allowed: the hash of its token, the code both sides show | `allowed_id` FK to users |
| `last_backup` | `Wx.LastBackup` (`lib/wx/last_backup.ex`) | When `bin/self-host backup` last ran, and its size: one row, or none | none |
| `storage_deletions` | `Wx.Storage.Deletions` (`lib/wx/storage/deletions.ex`) | Keys of files' bytes still to delete, written in the transaction that deleted their row; tried every night until storage has deleted them | none |
| `sign_in_requests` | `Wx.SignIn.Request` | Email code and link, both hashed, with attempts and expiry | none |
| `mcp_urls` | `Wx.McpUrls.McpUrl` | Secret URLs (`kind` mcp, calendar, mail), hashed, `revoked_at`; an mcp URL belongs to an agent | `user_id`, no FK |
| `security_events` | `Wx.Security.Event` | The per-account security log | `user_id`, no FK |
| `history` | `Wx.History.Entry` | Snapshots of changed to-dos, lists, notes, comments, files, subtasks, links and pages, with the actor | `entity_id`, `list_id`, `task_id`, `actor_id`, no FKs |
| `invite_links` | `Wx.InviteLink` | One live link per list or folder (partial unique indexes), check "exactly one target" | `list_id` or `shared_folder_id` FK |
| `swept_ids` | `Wx.DeletedAtSweeper` | Ids of permanently deleted rows, kept for a year | none |
| `oban_jobs` | Oban | Reminder, email, push and cleanup jobs | |

## Rules the database enforces

| Rule | Where |
|---|---|
| Fractional positions compare bytewise | `COLLATE "C"` on `lists.position`, `tasks.position`, `list_memberships.sidebar_position` (`…_create_sync_core.exs`), `private_folders` and `folder_memberships` `sidebar_position` (`…_create_folders.exs`), `subtasks.position` (`…_create_subtasks.exs`) |
| Roles and statuses are known | check constraints `role_is_known`, `status_is_known` on both membership tables |
| One live membership per user and list / folder | partial unique indexes `list_memberships_live_user_list_index`, `folder_memberships_live_user_folder_index` (`WHERE deleted_at IS NULL`) |
| One live page per to-do | partial unique index `pages_one_live_per_task` (`…_create_pages.exs`); a page create also locks its to-do, so a second create gets a 409 with the first page instead of hitting the index |
| One live setting per key, preference per list, reminder and read marker per to-do | `settings_live_user_key_index`, `list_preferences_live_user_list_index`, `reminders_live_user_task_index`, `read_markers_live_user_task_index` |
| A list is shared directly or through a folder, never both | triggers `list_memberships_not_in_shared_folder` and `lists_in_shared_folder_have_no_memberships` (`…_create_folders.exs`) |
| Only to-dos complete; kinds are known | `tasks_only_todos_complete`, `tasks_kind` (`…_create_mixed_lists.exs`) |
| Recurrence types, file states, sort modes | `recurrence_type_is_known`, `state_is_known`, `sort_is_known` |
| No foreign keys to `users` | dropped in `…_drop_user_foreign_keys.exs`: a FK check's share lock on a user, upgraded by the bump, could deadlock. Deleted accounts are soft-deleted first. |

What the database does **not** enforce: that a membership's `private_folder_id` belongs to the same user (checked in `Wx.Lists`, `lib/wx/lists.ex`), one Inbox per user (made in `Wx.Accounts.create_user/2`), and `created_by_id`/`author_id` pointing at real users.

## The revision tree

Only the walk reads revisions. Each synced row has one, and a write bumps the row and every ancestor on every path up to every affected user's root, in the same transaction (`Wx.Sync.Tree.bump/1`, `lib/wx/sync/tree.ex`).

```mermaid
flowchart BT
  subgraph listkids["List children (copy list_id down)"]
    note["note"]
    comment["comment"]
    message["message<br/>(the list's chat, no to-do)"]
    file["file"]
    subtask["subtask"]
    link["item_link"]
    page["page"]
  end
  task["task"]
  list["list"]
  sf["shared_folder"]
  lm["list_membership<br/>(accepted or pending)"]
  fm["folder_membership<br/>(accepted or pending)"]
  user["user"]
  root["root"]
  subgraph personal["User-scoped"]
    setting["setting"]
    pref["list_preference"]
    rem["reminder"]
    rm["read_marker"]
    pf["private_folder"]
    bl["block"]
  end

  task --> list
  listkids --> list
  list -- "not in a folder" --> lm
  list -- "in a shared folder" --> sf
  sf --> fm
  lm --> user
  fm --> user
  personal --> user
  user --> root
```

- **List children skip the to-do.** A new comment bumps the list chain, not the to-do (`lib/wx/list_items.ex`), because the walk fetches children per list (`GET /comments/revisions?list_id=…`), not per to-do.
- **Pending memberships carry the bump too.** An invitation downloads the list, so `bump_lists/3` bumps everyone who sees it, accepted or pending (`Access.seeing/1`).

## What each write bumps

New rows start at revision 1 and aren't bumped themselves. "Chain" means: the list, its shared folder (if any), every accepted or pending membership, those people's users and roots (`bump_lists/3`).

| Write | Bumps | Code |
|---|---|---|
| Create to-do | list chain | `lib/wx/tasks.ex` |
| Update to-do | to-do + list chain; a move bumps both lists' chains, plus the moved children | `tasks.ex` |
| Complete a repeating to-do | as update; the next occurrence and its copied page are new rows | `tasks.ex`, `Wx.Repeat` in `lib/wx/reminders.ex` |
| Delete / restore to-do | to-do + list chain | `tasks.ex` |
| Create note, comment, file, subtask, item link, link, page | list chain | `lib/wx/list_items.ex` |
| Update / delete one | the row + list chain | `list_items.ex` |
| Create chat message | list chain | `lib/wx/messages.ex` |
| Update / delete one | the row + list chain | `messages.ex` |
| Agent picks one up | the row + list chain | `lib/wx/chat_work.ex` |
| Create list (direct) | creator's user and root (list and owner membership are new) | `lib/wx/lists.ex` |
| Create list in a shared folder | folder + its memberships, their users, roots | `lists.ex` |
| Rename / reposition list | list chain | `lists.ex` |
| Delete list | list chain + every membership (pending ones too) | `lists.ex` |
| Invite to a list | list + accepted memberships + the invitee's user and root | `lib/wx/memberships.ex` |
| Change a membership | personal fields only: that membership, its user and root; otherwise list + target (and their agents, if they get less access too) + accepted | `memberships.ex` |
| Leave / remove | list + target + their agents' memberships + accepted | `memberships.ex` |
| Shared folder create / rename / delete | creator only / folder + memberships / lists + folder + memberships | `lib/wx/folders.ex` |
| Folder invite, membership change, leave | same pattern as list memberships, on the folder | `folders.ex` |
| Move a list between folders | list, source and destination folders, removed list memberships, accepted folder members, the mover | `folders.ex` |
| Share a private folder | moved lists, the private folder, removed and skipped memberships, the sharer | `folders.ex` |
| Private folder create / rename / delete | user and root / folder + user / folder + ungrouped memberships + user | `folders.ex` |
| Setting, reminder, read marker, block | the row + user and root | `lib/wx/user_items.ex` |
| List preference | the row + user and root | `lib/wx/preferences.ex` |
| Profile (name, avatar) | every list and shared folder the user is in, their accepted memberships, users and roots | `lib/wx/accounts.ex` |

These rules are tested with `assert_bumped/3` in `test/wx/sync/tree_test.exs` and `test/wx/folders_test.exs`.

## Personal fields

`sidebar_position` and `private_folder_id` on a membership belong to the membership's user. `Wx.Api.Json.mask_personal/2` (`lib/wx/api/json.ex`) replaces them with `"a0"` and `nil` for everyone else, in every reply and every broadcast, and `Wx.Memberships.update/3` ignores them when someone else sends them back. Changing only your own placement bumps only your own membership chain (`memberships.ex`), so other people's copies never go stale.

## Ids and positions

- Ids are UUIDv7 strings from the client (`Wx.Sync.Params.id/2`, `lib/wx/sync/params.ex`); the server generates them only for rows it creates itself (users, roots, Inboxes, repeat occurrences, history, tokens).
- Positions are fractional-index keys (`Wx.FractionalIndex`), validated in changesets and compared bytewise in Postgres. Ties break by id.
