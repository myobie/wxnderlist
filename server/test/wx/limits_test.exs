defmodule Wx.LimitsTest do
  # Not async: it changes the limits for everyone.
  use Wx.DataCase, async: false

  import Wx.SyncHelpers
  alias Wx.{Files, UUIDv7}

  setup do
    on_exit(fn -> Application.delete_env(:wxnderlist, :limits) end)
    limit(%{file_bytes: 100, person_bytes: 150})

    ann = user!("ann")
    {:ok, ann: ann, task: task!(ann, list!(ann, "Trip"), "Pack")}
  end

  defp limit(limits), do: Application.put_env(:wxnderlist, :limits, limits)

  defp params(c, size), do: %{"id" => UUIDv7.generate(), "task_id" => c.task.id, "name" => "a", "content_type" => "text/plain", "byte_size" => size}

  test "a file can't be over the limit, nor all of someone's files together", c do
    assert {:error, {:invalid, _}} = Files.create(c.ann, params(c, 101))
    first = params(c, 100)
    assert {:ok, _, _} = Files.create(c.ann, first)
    assert {:error, {:invalid, _}} = Files.create(c.ann, params(c, 60))
    assert {:ok, _, _} = Files.create(c.ann, params(c, 50))
    # Trying the same one again still works when you're full.
    assert {:ok, _, _} = Files.create(c.ann, first)
  end

  test "an upload bigger than the file said isn't accepted", c do
    {:ok, %{value: file}, _} = Files.create(c.ann, params(c, 3))
    # Not even one byte more.
    Wx.Storage.Memory.put(file.storage_key, "abcd")
    assert {:error, {:invalid, _}} = Files.update(c.ann, file.id, %{"revision" => file.revision, "state" => "ready"})
    Wx.Storage.Memory.put(file.storage_key, "abc")
    assert {:ok, _} = Files.update(c.ann, file.id, %{"revision" => file.revision, "state" => "ready"})
  end

  alias Wx.Api.Router
  defp id, do: UUIDv7.generate()
  defp full({:error, 422, %{message: message}}), do: assert(message =~ "at most")

  test "to-dos in a list, by adding or moving", c do
    list = list!(c.ann, "Small")
    limit(%{tasks_per_list: 1})
    assert {:ok, %{object: t}} = Router.call("POST", "tasks", %{"id" => id(), "list_id" => list.id, "title" => "One"}, c.ann)
    full(Router.call("POST", "tasks", %{"id" => id(), "list_id" => list.id, "title" => "Two"}, c.ann))
    full(Router.call("PUT", "tasks/#{c.task.id}", %{"revision" => c.task.revision, "list_id" => list.id}, c.ann))
    # Trying the first again, changing it, and making room all still work.
    assert {:ok, _} = Router.call("POST", "tasks", %{"id" => t.id, "list_id" => list.id, "title" => "One"}, c.ann)
    assert {:ok, %{object: t}} = Router.call("PUT", "tasks/#{t.id}", %{"revision" => t.revision, "title" => "Uno"}, c.ann)
    assert {:ok, _} = Router.call("DELETE", "tasks/#{t.id}", %{"revision" => t.revision}, c.ann)
    assert {:ok, _} = Router.call("POST", "tasks", %{"id" => id(), "list_id" => list.id, "title" => "Two"}, c.ann)
  end

  test "lists and folders a person has", c do
    limit(%{lists_per_person: 2, folders_per_person: 1})
    # The Inbox and Trip.
    full(Router.call("POST", "lists", %{"id" => id(), "title" => "Third"}, c.ann))
    assert {:ok, _} = Router.call("POST", "private_folders", %{"id" => id(), "title" => "A"}, c.ann)
    full(Router.call("POST", "private_folders", %{"id" => id(), "title" => "B"}, c.ann))
    full(Router.call("POST", "shared_folders", %{"id" => id(), "title" => "C"}, c.ann))
  end

  test "accepting a list counts; invitations don't, and have their own limit", c do
    bob = user!("bob")
    limit(%{lists_per_person: 1, invitations_per_person: 1})
    one = Repo.get!(Wx.List, c.task.list_id)
    assert {:ok, %{object: m}} = Router.call("POST", "list_memberships", %{"id" => id(), "list_id" => one.id, "email" => bob.email}, c.ann)
    full(Router.call("PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, bob))
    limit(%{})
    two = list!(c.ann, "Two")
    limit(%{invitations_per_person: 1})
    full(Router.call("POST", "list_memberships", %{"id" => id(), "list_id" => two.id, "email" => bob.email}, c.ann))
  end

  test "invitations to shared folders count too", c do
    bob = user!("bob")
    [one, two] = for t <- ["One", "Two"], do: elem(Router.call("POST", "shared_folders", %{"id" => id(), "title" => t}, c.ann), 1).object
    limit(%{invitations_per_person: 1})
    invite = &Router.call("POST", "folder_memberships", %{"id" => id(), "shared_folder_id" => &1.id, "email" => bob.email}, c.ann)
    assert {:ok, _} = invite.(one)
    full(invite.(two))
  end

  test "lists in a shared folder", c do
    {:ok, %{object: folder}} = Router.call("POST", "shared_folders", %{"id" => id(), "title" => "Home"}, c.ann)
    limit(%{lists_per_folder: 1})
    assert {:ok, _} = Router.call("POST", "lists", %{"id" => id(), "title" => "A", "shared_folder_id" => folder.id}, c.ann)
    full(Router.call("POST", "lists", %{"id" => id(), "title" => "B", "shared_folder_id" => folder.id}, c.ann))
  end

  test "lists moved into a shared folder, or out of one, and a folder shared with too many", c do
    list = fn title -> list!(c.ann, title) end
    {:ok, %{object: folder}} = Router.call("POST", "shared_folders", %{"id" => id(), "title" => "Home"}, c.ann)
    [a, b] = [list.("A"), list.("B")]
    move = fn l, to -> Wx.Folders.move_list(c.ann, l.id, %{"shared_folder_id" => to, "membership_id" => id()}) end
    limit(%{lists_per_folder: 1})
    assert {:ok, _} = move.(a, folder.id)
    assert {:error, {:invalid, "This folder is full" <> _}} = move.(b, folder.id)

    limit(%{lists_per_person: 1})
    assert {:error, {:invalid, "You have too many lists" <> _}} = move.(a, nil)
    limit(%{})
    assert {:ok, _} = move.(a, nil)

    {:ok, %{value: private}} = Wx.Folders.create_private(c.ann, %{"id" => id(), "title" => "Mine"})
    for l <- [a, b] do
      m = Enum.find(Wx.Sync.Reads.memberships_for_user(c.ann), &(&1.list_id == l.id))
      {:ok, _} = Wx.Memberships.update(c.ann, m.id, %{"revision" => m.revision, "private_folder_id" => private.id})
    end

    limit(%{lists_per_folder: 1})
    assert {:error, {:invalid, "This folder is full" <> _}} = Wx.Folders.share_private(c.ann, private.id, %{})
    assert is_nil(reload(private).deleted_at) and is_nil(reload(b).shared_folder_id)
  end

  test "what's on one to-do", c do
    limit(%{comments_per_task: 1, subtasks_per_task: 1})
    for {path, extra} <- [{"comments", %{"text" => "hi"}}, {"subtasks", %{"title" => "s", "position" => "a0"}}] do
      add = fn -> Router.call("POST", path, Map.merge(%{"id" => id(), "task_id" => c.task.id}, extra), c.ann) end
      assert {:ok, _} = add.()
      full(add.())
    end
  end

  test "how long text can be", c do
    limit(%{comment_length: 5, title_length: 5, document_bytes: 5})
    assert {:error, 422, _} = Router.call("POST", "comments", %{"id" => id(), "task_id" => c.task.id, "text" => "too long"}, c.ann)
    assert {:error, 422, _} = Router.call("POST", "lists", %{"id" => id(), "title" => "too long"}, c.ann)
    assert {:error, 422, _} = Router.call("POST", "notes", %{"id" => id(), "task_id" => c.task.id, "body" => Base.encode64("too long")}, c.ann)
  end

  test "agents, each with one connector URL at a time", c do
    limit(%{agents_per_person: 1, mcp_urls_per_person: 1})
    assert {:ok, %{agent: agent}} = Wx.Agents.create(c.ann, "Claude")
    assert {:error, {:invalid, _}} = Wx.Agents.create(c.ann, "Another")
    # A new URL replaces the old one, so it never runs into the limit.
    assert {:ok, _} = Wx.Agents.mcp_url(c.ann, agent.id)
    assert {:ok, _} = Wx.Agents.mcp_url(c.ann, agent.id)
  end

  test "a backup too big to build says so", c do
    Application.put_env(:wxnderlist, :max_backup_bytes, 10)
    on_exit(fn -> Application.delete_env(:wxnderlist, :max_backup_bytes) end)
    assert {:ok, _, []} = Wx.Backup.export(c.ann)
    {:ok, _, _} = Files.create(c.ann, params(c, 50))
    assert {:error, 413, _} = Wx.Backup.export(c.ann)
  end

  describe "the upload sweeper" do
    defp days_ago(n), do: DateTime.add(DateTime.utc_now(), -n * 86_400)
    defp sweep, do: :ok = Wx.UploadSweeper.perform(%Oban.Job{})

    test "deletes files never uploaded after two days, with their bytes; leaves the rest", c do
      {:ok, %{value: old}, _} = Files.create(c.ann, params(c, 3))
      {:ok, %{value: new}, _} = Files.create(c.ann, params(c, 3))
      {:ok, %{value: done}, _} = Files.create(c.ann, params(c, 3))
      for f <- [old, done], do: Wx.Storage.Memory.put(f.storage_key, "abc")
      {:ok, _} = Files.update(c.ann, done.id, %{"revision" => done.revision, "state" => "ready"})
      Repo.update_all(where(Wx.Attachment, [f], f.id in ^[old.id, done.id]), set: [created_at: days_ago(3)])
      before = reload(Repo.get!(Wx.List, c.task.list_id)).revision
      sweep()
      assert Repo.get!(Wx.Attachment, old.id).deleted_at
      refute Wx.Storage.exists?(old.storage_key)
      refute Repo.get!(Wx.Attachment, new.id).deleted_at
      refute Repo.get!(Wx.Attachment, done.id).deleted_at
      assert Wx.Storage.exists?(done.storage_key)
      # Devices hear about it the usual way.
      assert Repo.get!(Wx.List, c.task.list_id).revision > before
    end

    test "runs on its own every hour" do
      {_, opts} = Enum.find(Application.get_env(:wxnderlist, Oban)[:plugins], &match?({Oban.Plugins.Cron, _}, &1))
      assert Enum.any?(opts[:crontab], &match?({_, Wx.UploadSweeper}, &1))
    end
  end

  test "an import says what didn't fit, and brings in the rest", c do
    limit(%{tasks_per_list: 2, subtasks_per_task: 1})
    tasks = [%{"title" => "One", "checklist" => ["a", "b"]}, %{"title" => "Two", "completed" => true}, %{"title" => "Three"}]

    assert {:ok, %{lists: 1, tasks: 2, skipped: 2}} =
             Wx.Api.Router.call("POST", "import/generic", %{"lists" => [%{"title" => "Big", "tasks" => tasks}]}, c.ann)
  end

  test "a list that can't be copied whole isn't copied at all", c do
    for n <- 1..2, do: task!(c.ann, %{id: c.task.list_id}, "Item #{n}")
    limit(%{tasks_per_list: 2})
    id = UUIDv7.generate()
    assert {:error, 422, %{message: _}} = Wx.Api.Router.call("POST", "lists/#{c.task.list_id}/duplicate", %{"id" => id}, c.ann)
    assert %{deleted_at: %DateTime{}} = Wx.Repo.get!(Wx.List, id)
  end

  test "completing a repeating to-do in a full list is refused: the next one has no room", c do
    list = list!(c.ann, "Chores")
    plants = task!(c.ann, list, "water plants", %{"recurrence_type" => "week", "recurrence_interval" => 1, "due_date" => "2026-12-26"})
    once = task!(c.ann, list, "fix the tap")
    limit(%{tasks_per_list: 2})
    complete = fn task -> Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "completed" => true}, c.ann) end

    assert {:error, 422, %{message: "This list is full" <> _}} = complete.(plants)
    refute reload(plants).completed
    # One that doesn't repeat makes nothing new.
    assert {:ok, _} = complete.(once)

    limit(%{tasks_per_list: 3})
    assert {:ok, _} = complete.(plants)
    # Done again after being undone: its next one is there already, so it needs no room.
    {:ok, _} = Router.call("PUT", "tasks/#{plants.id}", %{"revision" => reload(plants).revision, "completed" => false}, c.ann)
    assert {:ok, _} = complete.(plants)
  end
end
