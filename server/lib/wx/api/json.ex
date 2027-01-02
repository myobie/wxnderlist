defmodule Wx.Api.Json do
  @moduledoc """
  Wire format for entities. Every object carries `type`, `id` and `revision`.
  Deleted rows serialize with `deleted_at` set; clients treat them as gone.
  """

  alias Wx.{ListMembership, Root, Task, User}

  def encode(%Root{} = r), do: base("root", r)

  def encode(%User{} = u) do
    base("user", u) |> Map.merge(%{root_id: u.root_id, name: u.name, email: u.email, avatar_key: u.avatar_key, kind: u.kind, owner_id: u.owner_id, agent_color: u.agent_color, pickup_from: if(u.kind == "agent", do: u.pickup_from)})
  end

  def encode(%Wx.List{} = l) do
    base("list", l)
    |> Map.merge(%{
      title: l.title,
      position: l.position,
      is_inbox: l.is_inbox,
      mixed: l.mixed,
      shared_folder_id: l.shared_folder_id,
      created_by_id: l.created_by_id,
      deleted_by_id: l.deleted_by_id
    })
  end

  def encode(%ListMembership{} = m) do
    base("list_membership", m)
    |> Map.merge(%{
      user_id: m.user_id,
      list_id: m.list_id,
      role: m.role,
      can_invite: m.can_invite,
      status: m.status,
      invited_by_id: m.invited_by_id,
      sidebar_position: m.sidebar_position,
      private_folder_id: m.private_folder_id,
      created_by_id: m.created_by_id
    })
  end

  def encode(%Task{} = t) do
    base("task", t)
    |> Map.merge(%{
      list_id: t.list_id,
      title: t.title,
      kind: t.kind,
      url: t.url,
      position: t.position,
      starred: t.starred,
      due_date: t.due_date && Date.to_iso8601(t.due_date),
      recurrence_type: t.recurrence_type,
      recurrence_interval: t.recurrence_interval,
      recurrence_days: t.recurrence_days,
      recurrence_from: t.recurrence_from,
      completed: t.completed,
      completed_at: datetime(t.completed_at),
      completed_by_id: t.completed_by_id,
      created_via: t.created_via,
      assigned_via: t.assigned_via,
      completed_via: t.completed_via,
      agent_claimed: t.agent_claimed,
      next_occurrence_id: t.next_occurrence_id,
      assignee_id: t.assignee_id,
      assigned_by_id: t.assigned_by_id,
      assigned_at: datetime(t.assigned_at),
      created_by_id: t.created_by_id,
      deleted_by_id: t.deleted_by_id
    })
  end

  def encode(%Wx.Trash.Gone{} = g), do: gone(g)

  def encode(%Wx.PrivateFolder{} = f) do
    base("private_folder", f) |> Map.merge(%{user_id: f.user_id, title: f.title, sidebar_position: f.sidebar_position})
  end

  def encode(%Wx.SharedFolder{} = f) do
    base("shared_folder", f) |> Map.merge(%{title: f.title, created_by_id: f.created_by_id, deleted_by_id: f.deleted_by_id})
  end

  def encode(%Wx.FolderMembership{} = m) do
    base("folder_membership", m)
    |> Map.merge(%{
      user_id: m.user_id,
      shared_folder_id: m.shared_folder_id,
      role: m.role,
      can_invite: m.can_invite,
      status: m.status,
      invited_by_id: m.invited_by_id,
      sidebar_position: m.sidebar_position,
      created_by_id: m.created_by_id
    })
  end

  def encode(%Wx.Setting{} = s) do
    base("setting", s) |> Map.merge(%{user_id: s.user_id, key: s.key, value: s.value})
  end

  def encode(%Wx.Note{} = n) do
    base("note", n)
    |> Map.merge(%{
      task_id: n.task_id,
      list_id: n.list_id,
      body: Base.encode64(n.body || ""),
      plain_text: n.plain_text,
      checklist: n.checklist,
      checklist_total: n.checklist_total,
      checklist_done: n.checklist_done,
      created_by_id: n.created_by_id
    })
  end

  def encode(%Wx.Page{} = p) do
    base("page", p)
    |> Map.merge(%{
      task_id: p.task_id,
      list_id: p.list_id,
      body: Base.encode64(p.body || ""),
      plain_text: p.plain_text,
      created_by_id: p.created_by_id
    })
  end

  def encode(%Wx.Comment{} = c) do
    base("comment", c)
    |> Map.merge(%{task_id: c.task_id, list_id: c.list_id, author_id: c.author_id, created_via: c.created_via, text: c.text, edited_at: datetime(c.edited_at)})
  end

  def encode(%Wx.Message{} = m) do
    base("message", m)
    |> Map.merge(%{list_id: m.list_id, author_id: m.author_id, created_via: m.created_via, text: m.text, edited_at: datetime(m.edited_at), picked_up: m.picked_up, answers_id: m.answers_id})
  end

  def encode(%Wx.ItemLink{} = l) do
    base("item_link", l)
    |> Map.merge(%{task_id: l.task_id, other_task_id: l.other_task_id, list_id: l.list_id, other_list_id: l.other_list_id, created_by_id: l.created_by_id})
  end

  def encode(%Wx.Link{} = l) do
    base("link", l)
    |> Map.merge(%{
      task_id: l.task_id,
      list_id: l.list_id,
      url: l.url,
      title: l.title,
      description: l.description,
      image_url: l.image_url,
      site_name: l.site_name,
      snapshot_file_id: l.snapshot_file_id,
      position: l.position,
      created_by_id: l.created_by_id
    })
  end

  def encode(%Wx.Subtask{} = s) do
    base("subtask", s)
    |> Map.merge(%{task_id: s.task_id, list_id: s.list_id, title: s.title, completed: s.completed, position: s.position, created_by_id: s.created_by_id})
  end

  def encode(%Wx.Attachment{} = f) do
    base("file", f)
    |> Map.merge(%{
      task_id: f.task_id,
      list_id: f.list_id,
      uploader_id: f.uploader_id,
      name: f.name,
      content_type: f.content_type,
      byte_size: f.byte_size,
      state: f.state
    })
  end

  def encode(%Wx.Reminder{} = r) do
    base("reminder", r)
    |> Map.merge(%{
      user_id: r.user_id,
      task_id: r.task_id,
      remind_at: datetime(r.remind_at),
      mode: r.mode,
      day_offset: r.day_offset,
      local_time: r.local_time && r.local_time |> Time.truncate(:second) |> Time.to_iso8601() |> String.slice(0, 5),
      time_zone: r.time_zone,
      snoozed_until: r.snoozed_until && datetime(r.snoozed_until)
    })
  end

  def encode(%Wx.ReadMarker{} = m) do
    base("read_marker", m) |> Map.merge(%{user_id: m.user_id, task_id: m.task_id, read_through_id: m.read_through_id})
  end

  def encode(%Wx.Block{} = b) do
    base("block", b) |> Map.merge(%{user_id: b.user_id, blocked_user_id: b.blocked_user_id, blocked_name: b.blocked_name, blocked_email: b.blocked_email})
  end

  def encode(%Wx.ListPreference{} = p) do
    base("list_preference", p)
    |> Map.merge(%{user_id: p.user_id, list_id: p.list_id, sort: p.sort, manual_order: p.manual_order, group_by: p.group_by, chat_read_through_id: p.chat_read_through_id})
  end

  @doc """
  Sidebar placement on a membership is personal. Other people get a fixed
  placeholder, so it's never shared and never goes stale on their devices.
  Applies to anything shaped like an encoded entity, or lists and maps of them.
  """
  def mask_personal(%{type: type, user_id: owner} = object, viewer_id)
      when type in ["list_membership", "folder_membership"] and owner != viewer_id do
    object |> Map.put(:sidebar_position, "a0") |> then(&if Map.has_key?(&1, :private_folder_id), do: Map.put(&1, :private_folder_id, nil), else: &1)
  end

  def mask_personal(list, viewer_id) when is_list(list), do: Enum.map(list, &mask_personal(&1, viewer_id))

  def mask_personal(%{} = map, viewer_id) when not is_struct(map) do
    Map.new(map, fn {k, v} -> {k, mask_personal(v, viewer_id)} end)
  end

  def mask_personal(other, _viewer_id), do: other

  @doc "A stand-in sent to users who may no longer see an object: just enough to remove it."
  def gone(row), do: %{type: type_of(row), id: row.id, gone: true}

  def type_of(%Wx.Trash.Gone{type: type}), do: type
  def type_of(%Root{}), do: "root"
  def type_of(%User{}), do: "user"
  def type_of(%Wx.List{}), do: "list"
  def type_of(%ListMembership{}), do: "list_membership"
  def type_of(%Task{}), do: "task"
  def type_of(%Wx.PrivateFolder{}), do: "private_folder"
  def type_of(%Wx.SharedFolder{}), do: "shared_folder"
  def type_of(%Wx.FolderMembership{}), do: "folder_membership"
  def type_of(%Wx.ListPreference{}), do: "list_preference"
  def type_of(%Wx.Setting{}), do: "setting"
  def type_of(%Wx.Reminder{}), do: "reminder"
  def type_of(%Wx.ReadMarker{}), do: "read_marker"
  def type_of(%Wx.Block{}), do: "block"
  def type_of(%Wx.Note{}), do: "note"
  def type_of(%Wx.Page{}), do: "page"
  def type_of(%Wx.Comment{}), do: "comment"
  def type_of(%Wx.Message{}), do: "message"
  def type_of(%Wx.Subtask{}), do: "subtask"
  def type_of(%Wx.ItemLink{}), do: "item_link"
  def type_of(%Wx.Link{}), do: "link"
  def type_of(%Wx.Attachment{}), do: "file"

  defp base(type, row) do
    %{
      type: type,
      id: row.id,
      revision: row.revision,
      created_at: datetime(row.created_at),
      updated_at: datetime(row.updated_at),
      deleted_at: datetime(row.deleted_at)
    }
  end

  defp datetime(nil), do: nil
  defp datetime(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
end
