defmodule Wx.Limits do
  @moduledoc """
  How much of everything there can be (docs/limits.md), so nothing grows without
  end. The numbers are in fixtures/limits.json, shared with the apps: an app stops
  you at a limit before it saves anything, and the server is the backstop.

  Counts are of live rows. Two writes at the same moment can go a little over.
  `config :wxnderlist, :limits, %{...}` overrides some (tests do).
  """

  import Ecto.Query
  alias Wx.{FolderMembership, ListMembership, PrivateFolder, Repo, Task, User}

  @fixture_path Path.expand("../../../fixtures/limits.json", __DIR__)
  @external_resource @fixture_path
  @limits @fixture_path |> File.read!() |> Jason.decode!() |> Map.new(fn {k, v} -> {String.to_atom(k), v} end)

  def all, do: Map.merge(@limits, Application.get_env(:wxnderlist, :limits, %{}))
  def get(name), do: Map.fetch!(all(), name)

  @doc "Whether `adding` more fit. `message` says what there's too much of."
  def check(name, count, message, adding \\ 1) do
    if count + adding <= get(name), do: :ok, else: {:error, {:invalid, "#{message} (at most #{get(name)})."}}
  end

  def task(list_id, adding \\ 1), do: tasks_counted(count(from t in Task, where: t.list_id == ^list_id and is_nil(t.deleted_at)), adding)

  @doc "The to-do limit for a list holding this many (when they were counted with something else)."
  def tasks_counted(n, adding \\ 1), do: check(:tasks_per_list, n, "This list is full", adding)

  def list(%User{id: id}) do
    own = count(from m in ListMembership, where: m.user_id == ^id and m.status == "accepted" and is_nil(m.deleted_at))
    check(:lists_per_person, own, "You have too many lists")
  end

  def list_in_folder(folder_id, adding \\ 1),
    do: check(:lists_per_folder, count(from l in Wx.List, where: l.shared_folder_id == ^folder_id and is_nil(l.deleted_at)), "This folder is full", adding)

  def folder(%User{id: id}) do
    own = count(from f in PrivateFolder, where: f.user_id == ^id and is_nil(f.deleted_at))
    shared = count(from m in FolderMembership, where: m.user_id == ^id and m.status == "accepted" and is_nil(m.deleted_at))
    check(:folders_per_person, own + shared, "You have too many folders")
  end

  # So nobody can bury someone in invitations (these don't count as their lists).
  def invitation(%User{id: id}) do
    lists = count(from m in ListMembership, where: m.user_id == ^id and m.status == "pending" and is_nil(m.deleted_at))
    folders = count(from m in FolderMembership, where: m.user_id == ^id and m.status == "pending" and is_nil(m.deleted_at))
    check(:invitations_per_person, lists + folders, "They have too many invitations waiting")
  end

  @doc "Room for one more block (docs/features.md, Report and block)."
  def block(%User{id: id}) do
    check(:blocks_per_person, count(from b in Wx.Block, where: b.user_id == ^id and is_nil(b.deleted_at)), "You've blocked too many people")
  end

  @children %{comment: :comments_per_task, subtask: :subtasks_per_task, note: :notes_per_task, link: :links_per_task, file: :files_per_task, item_link: :item_links_per_task}

  def child(type, schema, task_id) do
    case @children[type] do
      nil -> :ok
      name -> check(name, count(from r in schema, where: r.task_id == ^task_id and is_nil(r.deleted_at)), "This to-do is full")
    end
  end

  @doc "A changeset's text field can't be longer than a limit (checked when it changes)."
  def validate_text(changeset, field, name), do: Ecto.Changeset.validate_length(changeset, field, max: get(name))
  def validate_bytes(changeset, field, name), do: Ecto.Changeset.validate_length(changeset, field, max: get(name), count: :bytes)

  defp count(query), do: Repo.aggregate(query, :count)
end
