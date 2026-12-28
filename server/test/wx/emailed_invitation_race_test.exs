defmodule Wx.EmailedInvitationRaceTest do
  @moduledoc "Two people opening one emailed invitation at the same moment: one joins, in real transactions (as people_race_test.exs)."
  use ExUnit.Case, async: false
  import Ecto.Query
  import Wx.SyncHelpers
  alias Wx.{InviteLink, InviteLinks, Repo, UUIDv7}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      %{rows: rows} = Repo.query!("SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename <> 'schema_migrations'")
      Repo.query!("TRUNCATE #{Enum.map_join(rows, ", ", fn [t] -> ~s("#{t}") end)} CASCADE")
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)
  end

  test "it works once" do
    ann = user!("ann")
    people = [user!("bob"), user!("cy")]

    for round <- 1..10 do
      list = list!(ann, "Trip #{round}")
      email = "friend#{round}@example.com"
      {:ok, _} = Wx.Api.Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => email}, ann)
      token = Repo.one!(from l in InviteLink, where: l.email == ^email) |> InviteLinks.emailed_url() |> String.split("/join/") |> List.last()

      results = people |> Enum.map(&Task.async(fn -> InviteLinks.join(&1, token) end)) |> Task.await_many(30_000)
      assert [{:error, :not_found}, {:ok, _}] = Enum.sort(results)

      ids = Enum.map(people, & &1.id)
      assert Repo.aggregate(from(m in Wx.ListMembership, where: m.list_id == ^list.id and m.user_id in ^ids and is_nil(m.deleted_at)), :count) == 1
    end
  end
end
