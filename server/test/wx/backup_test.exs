defmodule Wx.BackupTest do
  @moduledoc """
  A backup restored into another account brings everything along: lists in
  folders, shared lists (as your own), to-dos with their dates, repeats,
  stars, kinds and order, subtasks, notes (their documents), comments (others'
  named), files (their bytes), item links, settings, reminders, list orders
  and history. Restoring twice makes a second copy; a file that isn't a
  backup is refused.
  """
  use Wx.DataCase, async: false

  import Ecto.Query
  import Wx.SyncHelpers
  alias Wx.{Backup, Repo, UUIDv7}
  alias Wx.Api.Router

  defp post!(user, path, params) do
    {:ok, reply} = Router.call("POST", path, Map.put_new(params, "id", UUIDv7.generate()), user)
    reply.object
  end

  setup do
    ann = user!("ann")
    bob = user!("bob")

    folder = post!(ann, "private_folders", %{"title" => "Home", "sidebar_position" => "a1"})
    kitchen = post!(ann, "lists", %{"title" => "Kitchen", "membership_id" => UUIDv7.generate(), "sidebar_position" => "a2", "private_folder_id" => folder.id})
    {:ok, _} = Router.call("PUT", "lists/#{kitchen.id}", %{"revision" => kitchen.revision, "mixed" => true}, ann)

    tiles = task!(ann, kitchen, "Order tiles", %{"starred" => true, "due_date" => "2026-12-03", "recurrence_type" => "week", "recurrence_interval" => 2})
    grout = task!(ann, kitchen, "Grout guide", %{"kind" => "link", "url" => "https://example.com/grout"})
    done = task!(ann, kitchen, "Measure")
    {:ok, _} = Router.call("PUT", "tasks/#{done.id}", %{"revision" => reload(done).revision, "completed" => true}, ann)
    post!(ann, "subtasks", %{"task_id" => tiles.id, "title" => "Get quotes", "position" => "a0", "completed" => true})
    post!(ann, "subtasks", %{"task_id" => tiles.id, "title" => "Pick a colour", "position" => "a1"})
    Wx.Notes.add(ann, tiles.id, "Grout: warm grey\n- [ ] samples")
    post!(ann, "comments", %{"task_id" => tiles.id, "text" => "Ordered"})
    post!(ann, "item_links", %{"task_id" => tiles.id, "other_task_id" => grout.id})

    {:ok, %{object: file}} = Router.call("POST", "files", %{"id" => UUIDv7.generate(), "task_id" => tiles.id, "name" => "plan.pdf", "content_type" => "application/pdf", "byte_size" => 5}, ann)
    Wx.Storage.Memory.put(Repo.get!(Wx.Attachment, file.id).storage_key, "%PDF!")
    {:ok, _} = Router.call("PUT", "files/#{file.id}", %{"revision" => file.revision, "state" => "ready"}, ann)

    # Bob's list, shared with Ann; he comments there.
    trip = list!(bob, "Trip")
    share!(bob, trip, ann, "editor")
    m = Repo.one!(from m in Wx.ListMembership, where: m.list_id == ^trip.id and m.user_id == ^ann.id)
    {:ok, _} = Router.call("PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, ann)
    tent = task!(bob, trip, "Pack the tent", %{"assignee_id" => ann.id})
    post!(bob, "comments", %{"task_id" => tent.id, "text" => "Bring stakes"})

    inbox_task = task!(ann, inbox!(ann), "Call mom")
    later = DateTime.utc_now() |> DateTime.add(86_400) |> DateTime.to_iso8601()
    post!(ann, "reminders", %{"task_id" => inbox_task.id, "remind_at" => later})
    post!(ann, "settings", %{"key" => "theme", "value" => "Nord"})
    post!(ann, "settings", %{"key" => "group_by.starred", "value" => "none"})
    post!(ann, "list_preferences", %{"list_id" => kitchen.id, "sort" => "manual", "manual_order" => [grout.id, tiles.id], "group_by" => "tag"})

    {:ok, ann: ann, bob: bob}
  end

  # Everything a person sees, without ids: what has to survive the move.
  defp picture(user) do
    a = Backup.account(user)
    by_id = fn rows -> Map.new(rows, &{&1.id, &1}) end
    lists = by_id.(a.lists)
    tasks = by_id.(a.tasks)
    list_title = fn id -> if lists[id].is_inbox, do: "Inbox", else: lists[id].title end
    task_title = fn id -> tasks[id].title end

    %{
      folders: Enum.sort(Enum.map(a.private_folders, & &1.title)),
      lists: Enum.sort(for l <- a.lists, do: {list_title.(l.id), l.mixed}),
      tasks:
        Enum.sort(for t <- a.tasks, do: {list_title.(t.list_id), t.title, t.starred, t.due_date, t.completed, t.kind, t.url, t.position, if(t.completed, do: nil, else: t.recurrence_type), t.assignee_id == user.id}),
      subtasks: Enum.sort(for s <- a.subtasks, do: {task_title.(s.task_id), s.title, s.completed, s.position}),
      notes: Enum.sort(for n <- a.notes, do: {task_title.(n.task_id), n.plain_text, n.body}),
      links: Enum.sort(for l <- a.item_links, do: {task_title.(l.task_id), task_title.(l.other_task_id)}),
      files: Enum.sort(for f <- a.files, do: {task_title.(f.task_id), f.name, f.state}),
      settings: Enum.sort(for s <- a.settings, s.key in ["theme", "group_by.starred"], do: {s.key, s.value}),
      list_views: Enum.sort(for p <- a.list_preferences, do: {list_title.(p.list_id), p.sort, Enum.map(p.manual_order, task_title), p.group_by}),
      reminders: length(a.reminders)
    }
  end

  test "a restored backup brings everything along", c do
    {:ok, zip, []} = Backup.export(c.ann)
    carol = user!("carol")
    {:ok, counts} = Backup.restore(carol, zip)

    before = picture(c.ann)
    now = picture(carol)

    # Bob's shared list is Carol's own now; everything else is as it was.
    assert now.folders == before.folders
    assert now.lists == before.lists
    assert now.tasks == before.tasks
    assert now.subtasks == before.subtasks
    assert now.notes == before.notes
    assert now.links == before.links
    assert now.files == before.files
    assert now.settings == before.settings
    assert now.list_views == before.list_views
    assert [{"Kitchen", "manual", ["Grout guide", "Order tiles"], "tag"}] = now.list_views
    assert now.reminders == before.reminders

    # Comments: hers as hers, Bob's named.
    texts = Backup.account(carol).comments |> Enum.map(& &1.text) |> Enum.sort()
    assert texts == ["Ordered", "bob: Bring stakes"]

    # The file's bytes came along.
    [file] = Backup.account(carol).files
    assert Wx.Storage.Memory.read(Repo.get!(Wx.Attachment, file.id).storage_key) == {:ok, "%PDF!"}

    # History came along (for her own entities), and the shared list is owned by her.
    assert counts.history > 0
    trip = Repo.one!(from l in Wx.List, where: l.title == "Trip" and l.created_by_id == ^carol.id)
    assert Repo.exists?(from m in Wx.ListMembership, where: m.list_id == ^trip.id and m.user_id == ^carol.id and m.role == "owner")
  end

  test "restoring twice makes a second copy, nothing collides", c do
    {:ok, zip, []} = Backup.export(c.ann)
    carol = user!("carol")
    {:ok, _} = Backup.restore(carol, zip)
    {:ok, _} = Backup.restore(carol, zip)
    kitchens = Repo.all(from l in Wx.List, where: l.title == "Kitchen" and l.created_by_id == ^carol.id)
    assert length(kitchens) == 2
  end

  # A zip on disk, as an upload would be.
  defp file!(bytes) do
    path = Path.join(System.tmp_dir!(), "wx-test-#{UUIDv7.generate()}.wxbackup")
    File.write!(path, bytes)
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "a file that isn't a backup is refused" do
    carol = user!("carol")
    assert {:error, 422, _} = Backup.restore(carol, file!("not a zip"))
    assert {:error, 422, _} = Backup.restore(carol, "/no/such/file")
    {:ok, {_, zip}} = :zip.create(~c"x.zip", [{~c"account.json", ~s({"format":"something-else"})}], [:memory])
    assert {:error, 422, _} = Backup.restore(carol, file!(zip))
  end

  test "only account.json and files/<id> are unpacked: nothing lands outside the folder" do
    carol = user!("carol")
    {:ok, zip, []} = Backup.export(user!("ann"))
    {:ok, entries} = :zip.unzip(String.to_charlist(zip), [:memory])
    outside = "wx-escaped-#{UUIDv7.generate()}"
    {:ok, {_, evil}} = :zip.create(~c"x.zip", [{~c"../#{outside}", "x"}, {~c"files/../../#{outside}", "x"} | entries], [:memory])
    assert {:ok, _} = Backup.restore(carol, file!(evil))
    refute File.exists?(Path.join(System.tmp_dir!(), outside))
  end

  test "export streams: the backup is a zip on disk with each file's bytes", c do
    {:ok, zip, []} = Backup.export(c.ann)
    on_exit(fn -> File.rm(zip) end)
    {:ok, entries} = :zip.unzip(String.to_charlist(zip), [:memory])
    assert Enum.any?(entries, fn {name, bytes} -> match?(~c"files/" ++ _, name) and bytes == "%PDF!" end)
    # Nothing of the build is left behind but the zip.
    refute File.exists?(String.replace_suffix(zip, ".wxbackup", ""))
  end

  test "a zip that unpacks to more than the limit is refused before unpacking" do
    Application.put_env(:wxnderlist, :max_unzipped_backup_bytes, 10_000_000)
    on_exit(fn -> Application.delete_env(:wxnderlist, :max_unzipped_backup_bytes) end)
    carol = user!("carol")
    # 11 MB of zeros squeezes into a few kilobytes.
    big = :binary.copy(<<0>>, 11_000_000)
    {:ok, {_, zip}} = :zip.create(~c"x.zip", [{~c"files/a", big}], [:memory])
    assert byte_size(zip) < 100_000
    assert {:error, 413, %{message: "That backup unpacks to more than 10 MB."}} = Backup.restore(carol, file!(zip))
  end

  test "what was on a deleted to-do is in no backup, no export and not in the assistant's file tool", c do
    file = Repo.one!(from f in Wx.Attachment, where: f.name == "plan.pdf")
    tiles = Repo.get!(Wx.Task, file.task_id)
    assert {:content, _, _} = Wx.MCP.call("file", %{"file" => file.id}, c.ann)
    {:ok, _} = Router.call("DELETE", "tasks/#{tiles.id}", %{"revision" => tiles.revision}, c.ann)

    assert {:error, _} = Wx.MCP.call("file", %{"file" => file.id}, c.ann)
    for all <- [Wx.Export.for_user(c.ann), Backup.account(c.ann)], kind <- [:tasks, :subtasks, :notes, :comments, :files, :item_links, :links, :pages] do
      refute Enum.any?(all[kind], &(tiles.id in [&1[:id], &1[:task_id]])), "#{kind}"
    end

    # The rest is still there.
    assert [%{text: "Bring stakes"}] = Backup.account(c.ann).comments
    {:ok, zip, []} = Backup.export(c.ann)
    on_exit(fn -> File.rm(zip) end)
    {:ok, entries} = :zip.unzip(String.to_charlist(zip), [:memory])
    assert Enum.map(entries, &elem(&1, 0)) == [~c"account.json"]
  end

  test "a zip whose list of files takes too much memory is refused, whatever it says" do
    Application.put_env(:wxnderlist, :max_backup_list_words, 100_000)
    on_exit(fn -> Application.delete_env(:wxnderlist, :max_backup_list_words) end)
    {:ok, {_, zip}} = :zip.create(~c"x.zip", for(i <- 1..5_000, do: {~c"files/#{i}", ""}), [:memory])
    assert {:error, 413, _} = Backup.restore(user!("carol"), file!(zip))
  end

  test "an account.json that takes too much memory to read is refused" do
    Application.put_env(:wxnderlist, :max_backup_account_words, 1_000_000)
    on_exit(fn -> Application.delete_env(:wxnderlist, :max_backup_account_words) end)
    # Three bytes each, many times that once read.
    json = ~s({"format":"wxnderlist-backup","version":1,"settings":[) <> String.duplicate("[0],", 500_000) <> "0]}"
    {:ok, {_, zip}} = :zip.create(~c"x.zip", [{~c"account.json", json}], [:memory])
    assert {:error, 413, %{message: "That backup holds too much" <> _}} = Backup.restore(user!("carol"), file!(zip))
  end

  test "one backup is restored at a time on a machine", c do
    {:ok, zip, []} = Backup.export(c.ann)
    on_exit(fn -> File.rm(zip) end)
    Application.put_env(:wxnderlist, :restore_retries, 0)
    on_exit(fn -> Application.delete_env(:wxnderlist, :restore_retries) end)
    lock = {{Backup, :restoring}, self()}
    carol = user!("carol")
    true = :global.set_lock(lock, [node()], 0)
    try do
      assert {:error, 429, %{message: "Another backup" <> _}} = Task.async(fn -> Backup.restore(carol, zip) end) |> Task.await()
    after
      :global.del_lock(lock, [node()])
    end

    assert {:ok, _} = Backup.restore(carol, zip)
  end

  test "a zip that says it's smaller than it is, is refused too" do
    Application.put_env(:wxnderlist, :max_unzipped_backup_bytes, 10_000_000)
    on_exit(fn -> Application.delete_env(:wxnderlist, :max_unzipped_backup_bytes) end)
    carol = user!("carol")
    {:ok, {_, zip}} = :zip.create(~c"x.zip", [{~c"files/a", :binary.copy(<<0>>, 11_000_000)}], [:memory])
    # Its size, where the zip says it: 10 bytes instead.
    lying = :binary.replace(zip, <<11_000_000::little-32>>, <<10::little-32>>, [:global])
    assert lying != zip
    assert {:error, 413, %{message: "That backup unpacks to more than 10 MB."}} = Backup.restore(carol, file!(lying))
  end

  test "storage that can't be read: no backup, rather than one without its files", c do
    assert {:error, 503, %{message: message}} = Wx.FailingStorage.with_failing_storage(fn -> Backup.export(c.ann) end)
    assert message =~ "Try again"
    assert {:ok, _, []} = Backup.export(c.ann)
  end

  test "a file storage has lost is named, in the backup and when it's restored", c do
    [file] = Backup.account(c.ann).files
    Wx.Storage.Memory.delete(Repo.get!(Wx.Attachment, file.id).storage_key)
    assert {:ok, zip, ["plan.pdf"]} = Backup.export(c.ann)
    {:ok, entries} = :zip.unzip(String.to_charlist(zip), [:memory])
    {_, json} = List.keyfind(entries, ~c"account.json", 0)
    assert Jason.decode!(json)["missing_files"] == ["plan.pdf"]

    {:ok, counts} = Backup.restore(user!("carol"), zip)
    assert counts.skipped == %{files: 1}
    assert counts.note == "Left out: 1 file. Some files' contents weren't in the backup."
  end

  test "what an account refuses is counted and said, with everything that was on it", c do
    {:ok, zip, []} = Backup.export(c.ann)
    carol = user!("carol")
    on_exit(fn -> Application.delete_env(:wxnderlist, :limits) end)
    Application.put_env(:wxnderlist, :limits, %{tasks_per_list: 0})
    {:ok, counts} = Backup.restore(carol, zip)

    assert counts[:tasks] == nil
    assert %{tasks: 5, subtasks: 2, notes: 1, comments: 2, files: 1} = counts.skipped
    assert counts.note =~ "Left out: 5 to-dos, 2 subtasks"
    assert counts.note =~ "This list is full"
    assert Backup.account(carol).tasks == []

    # Nothing left out: nothing to say.
    Application.delete_env(:wxnderlist, :limits)
    {:ok, counts} = Backup.restore(user!("dan"), zip)
    refute Map.has_key?(counts, :note) or Map.has_key?(counts, :skipped)
  end
end
