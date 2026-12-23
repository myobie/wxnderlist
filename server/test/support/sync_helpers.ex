defmodule Wx.SyncHelpers do
  @moduledoc "Builders and revision snapshots for sync tests."

  import ExUnit.Assertions
  import Ecto.Query
  alias Wx.{Accounts, ListMembership, Lists, Memberships, Repo, Tasks, UUIDv7}

  def user!(name) do
    {:ok, user} = Accounts.create_user(%{name: name, email: "#{String.replace(name, " ", ".")}-#{System.unique_integer([:positive])}@example.com"})
    user
  end

  def reload(%mod{id: id}), do: Repo.get!(mod, id)

  def inbox!(user) do
    Wx.List
    |> join(:inner, [l], m in ListMembership, on: m.list_id == l.id)
    |> where([l, m], m.user_id == ^user.id and l.is_inbox)
    |> Repo.one!()
  end

  def membership!(user, list) do
    ListMembership
    |> where([m], m.user_id == ^user.id and m.list_id == ^list.id and is_nil(m.deleted_at))
    |> Repo.one!()
  end

  def list!(user, title \\ "List") do
    {:ok, result} = Lists.create(user, %{"id" => UUIDv7.generate(), "title" => title})
    result.value
  end

  def task!(user, list, title \\ "Task", extra \\ %{}) do
    params = Map.merge(%{"id" => UUIDv7.generate(), "list_id" => list.id, "title" => title}, extra)
    {:ok, result} = Tasks.create(user, params)
    result.value
  end

  @doc "Invites `invitee` to `list` and has them accept."
  def share!(owner, list, invitee, role \\ "editor") do
    {:ok, %{value: m}} =
      Memberships.invite(owner, %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => invitee.email, "role" => role})

    {:ok, %{value: m}} = Memberships.update(invitee, m.id, %{"revision" => m.revision, "status" => "accepted"})
    m
  end

  @doc "Current revision of each row, keyed by the row's id."
  def revisions(rows) do
    Map.new(rows, fn row -> {row.id, reload(row).revision} end)
  end

  @doc """
  Runs `fun`, then asserts which rows' revisions went up by exactly one and
  that the others did not change.
  """
  def assert_bumped(watched, expected_bumped, fun) do
    before = revisions(watched)
    result = fun.()
    after_ = revisions(watched)
    expected_ids = MapSet.new(expected_bumped, & &1.id)

    for row <- watched do
      delta = after_[row.id] - before[row.id]
      label = "#{inspect(row.__struct__)} #{Map.get(row, :title) || Map.get(row, :name) || row.id}"

      if MapSet.member?(expected_ids, row.id) do
        assert delta == 1, "expected #{label} to bump once, moved by #{delta}"
      else
        assert delta == 0, "expected #{label} not to change, moved by #{delta}"
      end
    end

    result
  end

  def root!(user), do: Repo.get!(Wx.Root, user.root_id)

  @doc """
  Runs `fun` and counts the queries it ran. Only this process's: the handler is
  global, and other tests run at the same time (it runs in the querying process).
  """
  def count_queries(fun) do
    me = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(id, [:wx, :repo, :query], fn _, _, _, _ -> if self() == me, do: send(me, {:counted_query, id}) end, nil)

    try do
      result = fun.()
      count = Stream.repeatedly(fn -> receive do {:counted_query, ^id} -> 1 after 0 -> nil end end) |> Enum.take_while(& &1) |> length()
      {result, count}
    after
      :telemetry.detach(id)
    end
  end
end
