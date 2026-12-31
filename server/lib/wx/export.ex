defmodule Wx.Export do
  @moduledoc """
  Everything a user can see, as one JSON document: their profile, settings,
  reminders and folders, and every list they can read with its to-dos, notes,
  comments, chat messages and file metadata (not file bytes; each file has a download route).
  Personal fields of other people's memberships are masked as in sync.
  """

  import Ecto.Query
  alias Wx.{Repo, User}
  alias Wx.Api.Json
  alias Wx.Sync.Reads

  def for_user(%User{} = user) do
    memberships = Reads.memberships_for_user(user)
    folder_memberships = Reads.folder_memberships_for_user(user)
    accepted_folder_ids = for m <- folder_memberships, m.status == "accepted", do: m.shared_folder_id
    direct_ids = for m <- memberships, m.status == "accepted", do: m.list_id

    folder_lists = Enum.flat_map(accepted_folder_ids, &Reads.lists_in_folder(user, &1))
    lists = Enum.uniq_by(Reads.lists_by_ids(user, direct_ids) ++ folder_lists, & &1.id)
    list_ids = Enum.map(lists, & &1.id)

    children = &rows(&1, list_ids)
    own = fn schema -> schema |> where([r], r.user_id == ^user.id and is_nil(r.deleted_at)) |> Repo.all() end

    %{
      exported_at: DateTime.utc_now(),
      user: Json.encode(Reads.user(user)),
      settings: encode(own.(Wx.Setting)),
      reminders: encode(own.(Wx.Reminder)),
      list_preferences: encode(own.(Wx.ListPreference)),
      private_folders: encode(Reads.private_folders(user)),
      shared_folders: encode(Reads.shared_folders_by_ids(user, accepted_folder_ids)),
      list_memberships: encode(memberships),
      folder_memberships: encode(folder_memberships),
      lists: encode(lists),
      tasks: encode(children.(Wx.Task)),
      notes: Enum.map(children.(Wx.Note), &Map.delete(Json.encode(&1), :body)),
      comments: encode(children.(Wx.Comment)),
      messages: encode(children.(Wx.Message)),
      files: encode(children.(Wx.Attachment)),
      subtasks: encode(children.(Wx.Subtask)),
      item_links: encode(children.(Wx.ItemLink)),
      links: encode(children.(Wx.Link)),
      pages: Enum.map(children.(Wx.Page), &Map.delete(Json.encode(&1), :body))
    }
  end

  @doc "These lists' rows of a kind, but not what was on a deleted to-do: its rows stay as they were until it's swept."
  def rows(schema, list_ids) do
    live = from r in schema, where: r.list_id in ^list_ids and is_nil(r.deleted_at), order_by: r.id
    on_a_task? = schema != Wx.Task and :task_id in schema.__schema__(:fields)
    Repo.all(if on_a_task?, do: join(live, :inner, [r], t in Wx.Task, on: t.id == r.task_id and is_nil(t.deleted_at)), else: live)
  end

  defp encode(rows), do: Enum.map(rows, &Json.encode/1)
end
