defmodule Wx.Api.Broadcast do
  @moduledoc """
  Live updates ("wet paint"). After a write commits, every affected user gets
  the full objects on their `user:<id>` topic. A user who can no longer see an
  object (removed from the list, task moved away) gets `%{gone: true}` instead.

  Each update also carries `revisions`: the new revision of every row the
  write bumped that is in this user's tree (their root, their memberships, the
  folder, the list, the to-dos and their children), from the bump itself.
  An app that holds each of those one behind knows this change is the only one
  since, applies it with those revisions and skips the walk; anything else (a
  revision further ahead, a row it doesn't have) means it missed something,
  and it walks. Objects carry the same new revisions.
  """

  alias Wx.{FolderMembership, ListMembership, Task}
  alias Wx.Api.Json
  alias Wx.Sync.Result

  @event "change"
  @list_children [Task, Wx.Note, Wx.Comment, Wx.Attachment, Wx.Subtask, Wx.ItemLink, Wx.Link, Wx.Page, Wx.Message]

  def topic(user_id), do: "user:#{user_id}"

  def changes(%Result{users: []}), do: :ok

  def changes(%Result{changes: changes, users: user_ids, revisions: bumped} = result) do
    list_ids =
      changes
      |> Enum.flat_map(fn
        %{__struct__: s, list_id: id} when s in @list_children -> [id]
        _ -> []
      end)
      |> Enum.concat(for({{s, _}, %{list_id: id}} when s in @list_children <- bumped, do: id))
      |> Enum.concat(for({{Wx.List, id}, _} <- bumped, do: id))
      |> Enum.uniq()

    readable = if list_ids == [], do: MapSet.new(), else: Wx.Sync.Reads.readable_pairs(user_ids, list_ids)
    changes = Enum.map(changes, &with_bumped_revision(&1, bumped))

    for user_id <- user_ids do
      own = for %{user_id: ^user_id} = row <- result.private, do: row |> with_bumped_revision(bumped) |> Json.encode()
      objects = (Enum.map(changes, &visible_form(&1, user_id, readable)) ++ own) |> Json.mask_personal(user_id)
      revisions = revisions_for(bumped, user_id, readable)
      Phoenix.PubSub.broadcast(Wx.PubSub, topic(user_id), {:wx_change, %{objects: objects, revisions: revisions}})
    end

    :ok
  end

  @doc """
  The bumped rows in this user's tree, as `%{type, id, revision}`: their own
  root, user and memberships, the shared folders they're a member of, and the
  lists (and those lists' to-dos and children) they can read. Rows the walk
  doesn't compare (other people's roots, users and memberships, rows of
  their own outside the list tree) are left out.
  """
  def revisions_for(bumped, user_id, readable) do
    my_folders = for {{FolderMembership, _}, %{user_id: ^user_id, shared_folder_id: f}} <- bumped, into: MapSet.new(), do: f

    bumped
    |> Enum.filter(fn {{schema, id}, row} -> in_tree?(schema, id, row, user_id, readable, my_folders) end)
    |> Enum.map(fn {{schema, id}, row} -> %{type: Json.type_of(struct(schema)), id: id, revision: row.revision} end)
    |> Enum.sort_by(&{&1.type, &1.id})
  end

  defp in_tree?(Wx.Root, _id, row, user_id, _, _), do: user_id in Map.get(row, :owners, [])
  defp in_tree?(Wx.User, id, _row, user_id, _, _), do: id == user_id
  defp in_tree?(s, _id, row, user_id, _, _) when s in [ListMembership, FolderMembership], do: row[:user_id] == user_id
  defp in_tree?(Wx.SharedFolder, id, _row, _, _, my_folders), do: MapSet.member?(my_folders, id)
  defp in_tree?(Wx.List, id, _row, user_id, readable, _), do: MapSet.member?(readable, {user_id, id})
  defp in_tree?(s, _id, row, user_id, readable, _) when s in @list_children, do: MapSet.member?(readable, {user_id, row[:list_id]})
  defp in_tree?(_, _, _, _, _, _), do: false

  # A written row as it was committed: its revision is the bump's (the struct still has the one before).
  defp with_bumped_revision(%{__struct__: s, id: id} = row, bumped) do
    case bumped do
      %{{^s, ^id} => %{revision: r}} -> %{row | revision: r}
      _ -> row
    end
  end

  defp with_bumped_revision(row, _), do: row

  @doc """
  Tells a user's open pages that something of theirs changed outside the sync
  tree (devices, secret URLs, agents, security events), so they reload. Apps
  get an empty change, which they ignore.
  """
  def user_changed(user_id) when is_binary(user_id) do
    Phoenix.PubSub.broadcast(Wx.PubSub, topic(user_id), {:wx_change, %{objects: []}})
    :ok
  end

  def event, do: @event

  # To-dos and their notes, comments and files, and chat messages: only for people who can read the list.
  defp visible_form(%{__struct__: s, list_id: list_id} = row, user_id, readable) when s in @list_children do
    if MapSet.member?(readable, {user_id, list_id}), do: Json.encode(row), else: Json.gone(row)
  end

  # A person who hasn't accepted yet, for whoever invited them: with the email that was invited, as when it's read.
  defp visible_form(%Wx.User{} = row, user_id, _readable), do: [row] |> Wx.UserEmails.as_seen_by(user_id) |> hd() |> Json.encode()

  defp visible_form(row, _user_id, _readable), do: Json.encode(row)
end
