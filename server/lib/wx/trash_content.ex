defmodule Wx.TrashContent do
  @moduledoc """
  The Trash as the web app draws it (WxCore's `TrashContent` and `TrashReading`): what's
  in it for one person, newest first, with what they may do to each row.
  """
  import Ecto.Query
  alias Wx.{MemberName, PageBlocks, Permissions, Repo, Task, Trash, TrashWords, User, Web}
  alias Wx.Sync.Reads

  @doc """
  `%{rows, emptying, nothing}`. A row is `%{id, kind, item, title, about, left, put_back, delete, deleting, inside, more}`
  (`inside`: what a deleted list or folder unfolds to, `%{id, title, kind, done}`; `more`: how much isn't listed);
  `emptying` is what Empty Trash asks, nil when there's nothing they may delete for good.
  """
  def make(%User{} = user, now \\ DateTime.utc_now()) do
    days = Trash.days()
    lists = Map.new(Web.readable_lists(user), &{&1.id, &1})
    may = may(user, lists)
    users = Web.users_by_id(user)

    items =
      for {t, list_id} <- tasks(Map.keys(lists)) do
        %{kind: "task", item: t.kind, id: t.id, title: t.title, list_id: list_id, count: nil, deleted_at: t.deleted_at, deleted_by_id: t.deleted_by_id, items: []}
      end

    things = for l <- Trash.lists(user), do: Map.merge(l, %{kind: l.type, item: l.type, list_id: nil})

    rows =
      for i <- Enum.sort_by(items ++ things, &{DateTime.to_unix(&1.deleted_at, :microsecond), &1.id}, :desc) do
        list = lists[i.list_id]
        by = cond do
          i.deleted_by_id == user.id -> ""
          m = MemberName.for_user(users, i.deleted_by_id) -> m.name
          true -> nil
        end
        {put_back, delete} = if list, do: may[list.id], else: {true, true}
        left = days_left(i.deleted_at, days, now)
        about = TrashWords.about(i.kind, %{list: list && if(list.is_inbox, do: "Inbox", else: list.title), count: i.count, by: by, days_left: left})
        %{id: i.id, kind: i.kind, item: i.item, title: i.title, about: about, left: TrashWords.left(left), put_back: put_back, delete: delete, deleting: TrashWords.deleting(i.kind, i.title, i.count),
          inside: i.items, more: TrashWords.more(i.count, length(i.items))}
      end

    mine = Enum.count(rows, & &1.delete)
    %{rows: rows, emptying: if(mine > 0, do: TrashWords.emptying(mine, length(rows) - mine)), nothing: TrashWords.nothing(days)}
  end

  @doc "Where the API puts a row back."
  def put_back_path("task", id), do: "tasks/#{id}/restore"
  def put_back_path("list", id), do: "trash/lists/#{id}/restore"
  def put_back_path("shared_folder", id), do: "trash/shared_folders/#{id}/restore"

  @doc "Whether the sidebar has the Trash: always, never, or when there's something in it. `setting`: `smart_list.trash`."
  def shown?(_user, "show"), do: true
  def shown?(_user, "hide"), do: false

  def shown?(user, _auto) do
    ids = Enum.map(Web.readable_lists(user), & &1.id)
    Repo.exists?(Trash.kept(from t in Task, where: t.list_id in ^ids and not is_nil(t.deleted_at))) or Trash.lists(user) != []
  end

  @doc "How many whole days are left before it's deleted for good (WxCore's `Trashed.daysLeft`)."
  def days_left(_at, nil, _now), do: nil
  def days_left(at, days, now), do: max(1, ceil(DateTime.diff(DateTime.add(at, days, :day), now, :second) / 86_400))

  # Each list's newest, up to the limit: read list by list, so one list never crowds out another.
  defp tasks([]), do: []

  defp tasks(list_ids) do
    newest = Trash.kept(from t in Task, where: t.list_id == parent_as(:list).id and not is_nil(t.deleted_at), order_by: [desc: t.deleted_at, desc: t.id], limit: ^Trash.limit())
    Repo.all(from l in Wx.List, as: :list, where: l.id in ^list_ids, inner_lateral_join: t in subquery(newest), on: true, select: {t, l.id})
  end

  # What this person may do in each list: `{put back, delete for good}`.
  defp may(user, lists) do
    direct = Map.new(Reads.memberships_for_user(user), &{&1.list_id, &1})
    folders = Map.new(Reads.folder_memberships_for_user(user), &{&1.shared_folder_id, &1})

    Map.new(lists, fn {id, l} ->
      m = if l.shared_folder_id, do: folders[l.shared_folder_id], else: direct[id]
      {id, {Permissions.can?(m, :write_tasks), Permissions.can?(m, :delete)}}
    end)
  end

  @doc "What's in a deleted list or folder, to read when it's open: its titles."
  def reading(%{inside: inside, more: more}) do
    lines =
      for i <- inside do
        case i.kind do
          "todo" -> %{kind: "subtask", text: i.title, done: i.done}
          kind when kind in ~w(file link) -> %{kind: kind, text: i.title}
          _ -> %{kind: "item", text: i.title, mark: "•", level: 0}
        end
      end

    if more, do: lines ++ [%{kind: "text", text: more}], else: lines
  end

  @doc """
  An item in the Trash, to read: what its page draws, then its comments, as
  `%{kind, text}` with `mark` and `level` (a list's item), `done` (a subtask), `by` (a comment).
  Empty for one this person can't read.
  """
  def reading(%User{} = user, task_id) do
    with true <- Wx.UUIDv7.valid?(task_id),
         [%{deleted_at: %DateTime{}} = task] <- Reads.tasks_by_ids(user, [task_id], trash: true),
         true <- Reads.member_of_list?(user, task.list_id) do
      page = Repo.one(from p in Wx.Page, where: p.task_id == ^task_id and is_nil(p.deleted_at), order_by: p.id, limit: 1)
      comments = Repo.all(from c in Wx.Comment, where: c.task_id == ^task_id and is_nil(c.deleted_at), order_by: c.id)
      users = Web.users_by_id(user)

      lines(Wx.Pages.blocks(page), Wx.Pages.children(task_id)) ++
        Enum.map(comments, &%{kind: "comment", text: &1.text, by: (MemberName.for_user(users, &1.author_id) || %{name: "Someone"}).name})
    else
      _ -> []
    end
  end

  @doc "What a page's blocks and rows say, line by line."
  def lines(blocks, children) do
    rows = for {_, of} <- children, r <- of, into: %{}, do: {r.id, r}
    texts = Map.new(blocks, &{&1["id"], &1})

    Enum.flat_map(PageBlocks.draw(blocks, children), fn
      %{"kind" => "text", "block" => id} -> text(texts[id])
      %{"kind" => "divider"} -> [%{kind: "divider", text: ""}]
      %{"kind" => "subtask", "id" => id} -> [%{kind: "subtask", text: rows[id].title, done: rows[id].completed}]
      %{"kind" => "file", "id" => id} -> [%{kind: "file", text: rows[id].name}]
      %{"kind" => "link", "id" => id} -> [%{kind: "link", text: link(rows[id])}]
      _ -> []
    end)
  end

  # The empty line a page ends with isn't something to read.
  defp text(%{"text" => text}) when text in [nil, ""], do: []

  defp text(%{"text" => text, "style" => style}) when style in ~w(bullet number),
    do: for({level, n, words} <- PageBlocks.items(text, style), do: %{kind: "item", text: words, mark: PageBlocks.marker(style, level, n), level: level})

  defp text(%{"text" => text} = block), do: [%{kind: block["style"] || "text", text: text}]
  defp text(_), do: []

  # WxCore's `LinkRecord.label`.
  defp link(%{title: title, url: url}) do
    cond do
      String.trim(title || "") != "" -> title
      String.starts_with?(String.downcase(url), "message:") -> "Email"
      true -> url |> String.replace(~r{\A(https?://|mailto:)?(www\.)?}i, "") |> String.trim_trailing("/")
    end
  end
end
