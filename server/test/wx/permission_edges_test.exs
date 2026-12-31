defmodule Wx.PermissionEdgesTest do
  @moduledoc "Small ways round a permission, a limit or a check, each shut."
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.{History, Repo, UUIDv7}
  alias Wx.Api.Router

  setup do
    ann = user!("ann")
    bob = user!("bob")
    {:ok, ann: ann, bob: bob, list: list!(ann, "House")}
  end

  defp put!(user, path, row, params) do
    {:ok, %{object: object}} = Router.call("PUT", "#{path}/#{row.id}", Map.put(params, "revision", reload(row).revision), user)
    object
  end

  test "changing a relative reminder doesn't tell someone removed from the list the due date it has now", c do
    m = share!(c.ann, c.list, c.bob)
    task = task!(c.ann, c.list, "Paint", %{"due_date" => "2027-12-14"})
    rule = %{"mode" => "relative", "day_offset" => -1, "local_time" => "18:00", "time_zone" => "Europe/Berlin"}
    {:ok, %{object: %{id: id}}} = Router.call("POST", "reminders", Map.merge(rule, %{"id" => UUIDv7.generate(), "task_id" => task.id}), c.bob)
    was = Repo.get!(Wx.Reminder, id)

    # While Bob can see the to-do, changing it works out the new time.
    put!(c.bob, "reminders", was, %{"day_offset" => -2})
    assert DateTime.compare(reload(was).remind_at, ~U[2027-12-12 17:00:00Z]) == :eq

    {:ok, _} = Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => reload(m).revision}, c.ann)
    put!(c.ann, "tasks", task, %{"due_date" => "2027-12-21"})

    reply = put!(c.bob, "reminders", was, %{"day_offset" => 1})
    assert reload(was).remind_at |> DateTime.compare(~U[2027-12-12 17:00:00Z]) == :eq
    refute inspect(reply) =~ "2027-12-2"
    # A to-do with its date taken away answers the same.
    put!(c.ann, "tasks", task, %{"due_date" => nil})
    put!(c.bob, "reminders", was, %{"day_offset" => 0})
    # It can still be deleted.
    assert {:ok, _} = Router.call("DELETE", "reminders/#{id}", %{"revision" => reload(was).revision}, c.bob)
  end

  test "saving a profile as it was writes nothing and wakes nobody", c do
    share!(c.ann, c.list, c.bob)
    {before, list} = {reload(c.ann), reload(c.list)}
    {:ok, result} = Wx.Accounts.update_profile(c.ann, c.ann.id, %{"name" => before.name, "revision" => before.revision})
    assert result.changes == [] and result.users == []
    assert reload(c.ann).revision == before.revision and reload(c.list).revision == list.revision

    # From an old revision it's still a conflict, and a new name still goes to everyone.
    {:ok, result} = Wx.Accounts.update_profile(c.ann, c.ann.id, %{"name" => "Ann Avery", "revision" => before.revision})
    assert c.bob.id in result.users
    assert {:error, 409, _} = Router.call("PUT", "users/#{c.ann.id}", %{"name" => "Ann Avery", "revision" => before.revision}, c.ann)
  end

  test "a to-do's history from a list you can't see stays with the people who can", c do
    private = list!(c.ann, "Private")
    {:ok, %{object: %{id: id}}} = Router.call("POST", "tasks", %{"id" => UUIDv7.generate(), "list_id" => private.id, "title" => "Surprise for Bob"}, c.ann)
    task = Repo.get!(Wx.Task, id)
    put!(c.ann, "tasks", task, %{"title" => "Dinner"})
    share!(c.ann, c.list, c.bob)
    put!(c.ann, "tasks", task, %{"list_id" => c.list.id})
    put!(c.bob, "tasks", task, %{"title" => "Dinner at eight"})

    {:ok, bobs} = History.for_task(c.bob, task.id)
    refute inspect(bobs) =~ "Surprise"
    assert Enum.any?(bobs, &(&1.text =~ "Dinner at eight"))

    {:ok, anns} = History.for_task(c.ann, task.id)
    assert inspect(anns) =~ "Surprise"
    assert length(anns) > length(bobs)

    # Ann keeps what she did there herself after the old list is deleted.
    {:ok, _} = Router.call("DELETE", "lists/#{private.id}", %{"revision" => reload(private).revision}, c.ann)
    {:ok, later} = History.for_task(c.ann, task.id)
    assert Enum.map(later, & &1.id) == Enum.map(anns, & &1.id)
  end

  test "an agent whose person's account is gone can't sign in, even if deleting the agent failed", c do
    {:ok, %{token: token}} = Router.call("POST", "agents", %{"name" => "Helper"}, c.ann)
    assert Wx.Accounts.user_for_token(token)
    Repo.update_all(from(u in Wx.User, where: u.id == ^c.ann.id), set: [deleted_at: DateTime.utc_now()])
    refute Wx.Accounts.user_for_token(token)
  end

  test "a membership id that's taken is refused, not an error on the server", c do
    taken = Repo.one!(from m in Wx.ListMembership, where: m.list_id == ^c.list.id, select: m.id)
    list = %{"id" => UUIDv7.generate(), "title" => "Trip", "membership_id" => taken}
    assert {:error, status, _} = Router.call("POST", "lists", list, c.ann)
    assert status in 400..499
    refute Repo.get(Wx.List, list["id"])

    ids = %{"id" => UUIDv7.generate(), "membership_id" => UUIDv7.generate()}
    {:ok, %{object: folder}} = Router.call("POST", "shared_folders", Map.put(ids, "title", "Plans"), c.ann)
    assert {:error, ^status, _} = Router.call("POST", "shared_folders", %{ids | "id" => UUIDv7.generate()} |> Map.put("title", "More"), c.ann)

    {:ok, %{object: private}} = Router.call("POST", "private_folders", %{"id" => UUIDv7.generate(), "title" => "Mine", "position" => "a0"}, c.ann)
    assert {:error, ^status, _} = Router.call("POST", "private_folders/#{private.id}/share", %{"shared_folder_id" => UUIDv7.generate(), "membership_id" => ids["membership_id"]}, c.ann)

    {:ok, _} = Router.call("POST", "lists/#{c.list.id}/move", %{"shared_folder_id" => folder.id, "membership_id" => UUIDv7.generate()}, c.ann)
    assert {:error, ^status, _} = Router.call("POST", "lists/#{c.list.id}/move", %{"shared_folder_id" => nil, "membership_id" => taken}, c.ann)
  end
end
