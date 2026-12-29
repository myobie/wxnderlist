defmodule Wx.Message do
  @moduledoc "One message in a list's chat (`Wx.Messages`)."
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "messages" do
    field :list_id, :binary_id
    field :author_id, :binary_id
    field :created_via, :string
    field :text, :string
    field :edited_at, :utc_datetime_usec
    # The agents that have picked it up, and when; the message an agent's own one answers (Wx.ChatWork).
    field :picked_up, :map, default: %{}
    field :answers_id, :binary_id
    synced_fields()
  end

  def create_changeset(message, attrs), do: message |> change(created_via: Wx.History.client_name()) |> cast_text(attrs)

  def changeset(message, attrs) do
    message
    |> cast_text(attrs)
    |> then(&if changed?(&1, :text), do: put_change(&1, :edited_at, DateTime.utc_now()), else: &1)
  end

  defp cast_text(message, attrs), do: message |> cast(attrs, [:text]) |> validate_required([:text]) |> Wx.Limits.validate_text(:text, :message_length)
end

defmodule Wx.Messages do
  @moduledoc """
  A list's chat: messages that belong to the list itself, not to a to-do.

  Everyone who can read the list reads them; whoever may comment writes them.
  Only the author edits a message. The author, or someone who manages members,
  deletes it. They sync like the list's other children (`Wx.ListItems`): a write
  bumps the list and everything above it.

  Off unless `LIST_CHAT=on`. Off, the routes answer `no_route` and a list's
  children have no `messages`; what was written before stays in the database.
  How far someone has read is on their `Wx.ListPreference` (`chat_read_through_id`).
  """

  import Ecto.Query
  alias Wx.{Limits, Lists, Message, Permissions, Repo, User}
  alias Wx.Sync.{Params, Reads, Result, Tree}
  alias Wx.Sync.Tree.Access

  def on?, do: Application.get_env(:wxnderlist, :list_chat, false) == true

  @doc "What the apps are told when they connect (`WxWeb.UserChannel`): `%{list_chat: true}` when it's on, nothing when it's off."
  def joined, do: if(on?(), do: %{list_chat: true}, else: %{})

  def create(%User{} = user, params) do
    with {:ok, id} <- Params.id(params) do
      Result.transact(fn ->
        case Repo.get(Message, id) do
          nil -> if Wx.DeletedAtSweeper.swept?(id), do: {:error, :not_found}, else: insert(user, id, params)
          row -> again(user, row)
        end
      end)
    end
  end

  # A retry of your own create gets the row back, but only while you can still write there.
  defp again(user, row) do
    cond do
      row.author_id != user.id -> {:error, :id_taken}
      by_ids(user, [row.id]) == [] -> {:error, :not_found}
      not Permissions.can?(Reads.membership_in_list(user, row.list_id), :comment) -> {:error, :forbidden}
      true -> %Result{value: row, changes: [row]}
    end
  end

  defp insert(user, id, params) do
    with {:ok, list} <- Lists.locked_live_list(Map.get(params, "list_id")),
         access = Tree.lock_access([list]),
         :ok <- Lists.authorize(Access.member(access, list.id, user.id), :comment),
         :ok <- room(list.id),
         {:ok, row} <- %Message{id: id, list_id: list.id, author_id: user.id, answers_id: answered(list.id, params["answers_id"])} |> Message.create_changeset(params) |> Repo.insert() |> saved() do
      %Result{value: row, changes: [row], users: Tree.bump_lists([list.id], access)}
    end
  end

  # The message it answers, in the same chat; nil for one that isn't there (any more).
  defp answered(list_id, id) do
    if Wx.UUIDv7.valid?(id), do: Repo.one(from m in Message, where: m.id == ^id and m.list_id == ^list_id, select: m.id)
  end

  def update(%User{} = user, id, params) do
    write(user, id, params, &may_edit/3, fn row -> row |> Message.changeset(params) |> Repo.update() |> saved() end)
  end

  def delete(%User{} = user, id, params) do
    write(user, id, params, &may_delete/3, fn row -> row |> Ecto.Changeset.change(deleted_at: DateTime.utc_now()) |> Repo.update() |> saved() end)
  end

  # Locks the message, then its list and access rows (the global order, Wx.Sync.Tree).
  defp write(user, id, params, allowed, change) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, row} <- locked_live(id),
             {:ok, list} <- Lists.locked_live_list(row.list_id),
             access = Tree.lock_access([list]),
             :ok <- allowed.(row, Access.member(access, list.id, user.id), user),
             :ok <- Params.check_revision(row, base),
             {:ok, _} <- change.(row) do
          users = Tree.bump_lists([list.id], access, %{rows: [{Message, id}]})
          row = Repo.get!(Message, id)
          %Result{value: row, changes: [row], users: users}
        end
      end)
    end
  end

  defp may_edit(%{author_id: id}, me, %{id: id}), do: Lists.authorize(me, :comment)
  defp may_edit(_row, me, _user), do: refused(me)

  defp may_delete(row, me, user) do
    if Permissions.can?(me, :manage_members), do: :ok, else: may_edit(row, me, user)
  end

  defp refused(me), do: if(Permissions.can?(me, :read), do: {:error, :forbidden}, else: {:error, :not_found})

  # ── Reads ────────────────────────────────────────────────────────────────

  def by_ids(%User{} = user, ids), do: user |> readable() |> where([m], m.id in ^ids) |> order_by(:id) |> Repo.all()

  @doc "A chat's latest `limit` messages (before the one `before`, if given), oldest first, and whether there are older ones."
  def latest(%User{} = user, list_id, limit, before \\ nil) do
    query = user |> readable() |> where([m], m.list_id == ^list_id) |> order_by(desc: :id) |> limit(^(limit + 1))
    rows = Repo.all(if Wx.UUIDv7.valid?(before), do: where(query, [m], m.id < ^before), else: query)
    {rows |> Enum.take(limit) |> Enum.reverse(), length(rows) > limit}
  end

  def revisions(%User{} = user, list_id) do
    user |> readable() |> where([m], m.list_id == ^list_id) |> order_by(:id) |> select([m], %{id: m.id, revision: m.revision}) |> Repo.all()
  end

  @doc "The live messages in lists this user can read (accepted or invited), as a query."
  def readable(%User{id: user_id}) do
    from m in Message,
      join: l in Wx.List,
      on: l.id == m.list_id and is_nil(l.deleted_at),
      where: is_nil(m.deleted_at) and m.list_id in subquery(Reads.readable_list_ids(user_id))
  end

  defp room(list_id) do
    count = Repo.aggregate(from(m in Message, where: m.list_id == ^list_id and is_nil(m.deleted_at)), :count)
    Limits.check(:messages_per_list, count, "This chat is full")
  end

  defp locked_live(id) do
    case Wx.UUIDv7.valid?(id) && Message |> where(id: ^id) |> lock("FOR NO KEY UPDATE") |> Repo.one() do
      %Message{deleted_at: nil} = row -> {:ok, row}
      _ -> {:error, :not_found}
    end
  end

  defp saved({:ok, row}), do: {:ok, row}
  defp saved({:error, changeset}), do: {:error, {:invalid, changeset}}
end
