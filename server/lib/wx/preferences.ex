defmodule Wx.ListPreference do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]


  schema "list_preferences" do
    field :user_id, :binary_id
    field :list_id, :binary_id
    field :sort, :string, default: "shared"
    field :manual_order, {:array, :binary_id}, default: []
    # What the list is grouped by (Wx.Grouping.choices(nil)); nil is its default.
    field :group_by, :string
    # The last message this person has seen in the list's chat (Wx.Messages).
    field :chat_read_through_id, :binary_id
    synced_fields()
  end

  def changeset(pref, attrs) do
    pref
    |> cast(attrs, [:sort, :manual_order, :group_by, :chat_read_through_id])
    |> validate_required([:sort])
    |> validate_inclusion(:sort, Wx.ListSort.values())
    |> validate_inclusion(:group_by, Wx.Grouping.choices(nil))
    |> unique_constraint([:user_id, :list_id], name: :list_preferences_live_user_list_index)
  end
end

defmodule Wx.Preferences do
  @moduledoc """
  Personal, per-list view settings. They live under the user: changing one
  bumps only your own user and root, never anyone else's.
  """

  import Ecto.Query
  alias Wx.{ListPreference, Repo, User}
  alias Wx.Sync.{Params, Reads, Result, Tree}

  def create(%User{} = user, params) do
    with {:ok, id} <- Params.id(params) do
      Result.transact(fn ->
        list_id = Map.get(params, "list_id")

        case Repo.get(ListPreference, id) do
          %ListPreference{user_id: owner} = pref when owner == user.id ->
            %Result{value: pref, changes: [pref]}

          %ListPreference{} ->
            {:error, :id_taken}

          nil ->
            # The insert's foreign-key checks take share locks on the list and
            # the user rows. Lock the list first, so we follow the global order
            # (lists before users) instead of deadlocking with a to-do edit.
            with true <- (Wx.UUIDv7.valid?(list_id) and Reads.readable_list?(user, list_id)) || {:error, :not_found},
                 _ <- Repo.one(from(l in Wx.List, where: l.id == ^list_id, lock: "FOR KEY SHARE", select: l.id)),
                 {:ok, pref} <-
                   %ListPreference{id: id, user_id: user.id, list_id: list_id}
                   |> ListPreference.changeset(params)
                   |> insert_row() do
              %Result{value: pref, changes: [pref], users: Tree.bump(%{users: [user.id]})}
            end
        end
      end)
    end
  end

  def update(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, pref} <- locked_own(user, id),
             :ok <- Params.check_revision(pref, base),
             {:ok, _} <- pref |> ListPreference.changeset(Map.take(params, ["sort", "manual_order", "group_by", "chat_read_through_id"])) |> update_row() do
          users = Tree.bump(%{list_preferences: [id], users: [user.id]})
          pref = Repo.get!(ListPreference, id)
          %Result{value: pref, changes: [pref], users: users}
        end
      end)
    end
  end

  def delete(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, pref} <- locked_own(user, id),
             :ok <- Params.check_revision(pref, base) do
          Repo.update_all(where(ListPreference, id: ^id), set: [deleted_at: DateTime.utc_now()])
          users = Tree.bump(%{list_preferences: [id], users: [user.id]})
          pref = Repo.get!(ListPreference, id)
          %Result{value: pref, changes: [pref], users: users}
        end
      end)
    end
  end

  def for_user(%User{id: id}) do
    ListPreference |> where([p], p.user_id == ^id and is_nil(p.deleted_at)) |> order_by(:id) |> Repo.all()
  end

  defp locked_own(user, id) do
    case Wx.UUIDv7.valid?(id) && ListPreference |> where(id: ^id) |> lock("FOR NO KEY UPDATE") |> Repo.one() do
      %ListPreference{user_id: owner, deleted_at: nil} = pref when owner == user.id -> {:ok, pref}
      _ -> {:error, :not_found}
    end
  end

  defp insert_row(changeset) do
    case Repo.insert(changeset) do
      {:ok, row} -> {:ok, row}
      {:error, cs} -> {:error, {:invalid, cs}}
    end
  end

  defp update_row(changeset) do
    case Repo.update(changeset) do
      {:ok, row} -> {:ok, row}
      {:error, cs} -> {:error, {:invalid, cs}}
    end
  end
end
