defmodule Wx.Backup do
  @moduledoc """
  Moving an account to another server (or a self-hosted one) without losing
  anything: everything you can see, in one file, and that file restored into
  an account elsewhere.

  A backup is a zip:

    * `account.json`: format, version, when, and every row: your profile,
      settings, reminders, list preferences, read markers, folders, the lists
      you can read (with your memberships) and everything in them: to-dos,
      subtasks, notes (their whole document, so later edits still merge),
      comments, chat messages, files, item links, links, pages, and their history; plus `people`, the names
      of everyone those rows mention.
    * `files/<file id>`: each file's bytes.

  Restoring goes through the API router like any client (so revisions,
  bumps and history are right on the new server), with fresh ids for every
  row (restoring twice makes two copies; nothing collides). What can't come
  along as it was, because the other people aren't on the new server:

    * Shared lists and shared folders become your own (re-invite people there).
    * Comments and chat messages by others keep their text, written as you with "Name: " first.
    * A to-do assigned to someone else is unassigned; to you, stays yours.
    * History keeps who did it by name; reminders in the past are dropped;
      a completed repeating to-do comes back completed, without its repeat
      (its next one is in the backup already).
  """

  import Ecto.Query
  alias Wx.{Repo, User}
  alias Wx.Api.{Json, Router}
  alias Wx.Sync.Reads

  @format "wxnderlist-backup"
  @version 1

  # ---- Export ----

  # Built on disk, a file at a time, and no bigger than a restore takes
  # (docs/limits.md). The server needs about twice this much free disk while
  # it builds one: the files, then the zip.
  @max_export 2_000_000_000

  @doc """
  The backup for this user, as the path of a zip in the temporary folder (the
  caller sends it and deletes it) and the names of files whose bytes storage
  no longer has (they're in account.json's `missing_files` too), or an error
  when its files are too big for one, or storage can't be read now: a backup
  never quietly leaves a file out. Files go from storage to disk to the zip,
  never whole into memory.
  """
  def export(%User{} = user), do: alone(user, fn -> make(user) end)

  @doc "Runs `fun` unless a backup of this person's is being made or restored already, on any of the machines."
  def alone(%User{id: id}, fun) do
    sweep_leftovers()
    lock = {{__MODULE__, id}, self()}
    nodes = [node() | Node.list()]

    if :global.set_lock(lock, nodes, 0) do
      try do
        fun.()
      after
        :global.del_lock(lock, nodes)
      end
    else
      {:error, 429, %{error: "busy", message: "A backup of yours is already being made or restored. Try again when it's done."}}
    end
  end

  # A server that stopped halfway leaves its temporary files. Six hours is longer than any backup takes.
  @leftover_seconds 6 * 3600
  @doc "Deletes the temporary files of backups, imports and assistants' files that never finished (when the server starts, and before each backup)."
  def sweep_leftovers do
    old = System.os_time(:second) - @leftover_seconds

    for path <- Path.wildcard(Path.join(System.tmp_dir!(), "wx-{backup,restore,upload,import,mcp-file}-*")),
        {:ok, %{mtime: at}} <- [File.stat(path, time: :posix)],
        at < old,
        do: File.rm_rf(path)

    :ok
  end

  # The most account.json may be: it's read whole into memory to restore it.
  @max_account 256_000_000
  defp max_account, do: Application.get_env(:wxnderlist, :max_backup_account_bytes, @max_account)

  defp make(user) do
    data = account(user)
    max = Application.get_env(:wxnderlist, :max_backup_bytes, @max_export)

    if data.files |> Enum.map(& &1.byte_size) |> Enum.sum() > max,
      do: {:error, 413, %{error: "too_large", message: "Your files are too big for one backup (#{size_text(max)}). Export as JSON instead, and download the files in the app."}},
      else: zip(data)
  end

  defp zip(data) do
    dir = temp_path("wx-backup")
    zip = dir <> ".wxbackup"
    File.mkdir_p!(Path.join(dir, "files"))

    try do
      fetched = for file <- data.files, file.state == "ready", do: {file, fetch(file, Path.join([dir, "files", file.id]))}

      if Enum.any?(fetched, &match?({_, {:error, _}}, &1)) do
        {:error, 503, %{error: "storage_unavailable", message: "Some of your files couldn't be read just now, so there's no backup yet. Try again in a few minutes."}}
      else
        missing = for {file, :missing} <- fetched, do: file.name
        files = for {file, :ok} <- fetched, do: ~c"files/#{file.id}"
        json = Path.join(dir, "account.json")
        File.write!(json, Jason.encode_to_iodata!(Map.put(data, :missing_files, missing)))

        # One that couldn't be restored isn't a backup.
        if File.stat!(json).size > max_account() do
          {:error, 413, %{error: "too_large", message: "Your lists and their history are too big for one backup (#{size_text(max_account())}). Export as JSON instead."}}
        else
          {:ok, _} = :zip.create(String.to_charlist(zip), [~c"account.json" | files], cwd: String.to_charlist(dir))
          {:ok, zip, missing}
        end
      end
    after
      File.rm_rf(dir)
    end
  end

  # :ok, :missing (storage says it has no such bytes, and never will), or an error worth another try.
  defp fetch(file, path, tries \\ 3) do
    key = storage_key(file.id)

    result =
      with {:ok, size} <- Wx.Storage.size(key),
           :ok <- Wx.Storage.download_to(key, path),
           {:ok, %{size: ^size}} <- File.stat(path) do
        :ok
      else
        {:error, :not_found} -> :missing
        {:error, reason} -> {:error, reason}
        {:ok, _} -> {:error, :incomplete}
      end

    if match?({:error, _}, result) and tries > 1, do: fetch(file, path, tries - 1), else: result
  end

  defp temp_path(prefix), do: Path.join(System.tmp_dir!(), "#{prefix}-#{Wx.UUIDv7.generate()}")

  @doc false
  def size_text(bytes) when bytes >= 1_000_000_000, do: "#{Float.round(bytes / 1_000_000_000, 1) |> to_string() |> String.replace_suffix(".0", "")} GB"
  def size_text(bytes) when bytes < 1_000_000, do: "less than 1 MB"
  def size_text(bytes), do: "#{div(bytes, 1_000_000)} MB"

  defp storage_key(file_id), do: Repo.one!(from f in Wx.Attachment, where: f.id == ^file_id, select: f.storage_key)

  @doc "Everything in the backup but the files' bytes, as a map."
  def account(%User{} = user) do
    memberships = Reads.memberships_for_user(user)
    folder_memberships = Reads.folder_memberships_for_user(user)
    folder_ids = for m <- folder_memberships, m.status == "accepted", do: m.shared_folder_id
    direct_ids = for m <- memberships, m.status == "accepted", do: m.list_id
    lists = Enum.uniq_by(Reads.lists_by_ids(user, direct_ids) ++ Enum.flat_map(folder_ids, &Reads.lists_in_folder(user, &1)), & &1.id)
    list_ids = Enum.map(lists, & &1.id)

    children = &Wx.Export.rows(&1, list_ids)
    own = fn schema -> schema |> where([r], r.user_id == ^user.id and is_nil(r.deleted_at)) |> Repo.all() end

    tasks = children.(Wx.Task)
    comments = children.(Wx.Comment)
    messages = children.(Wx.Message)
    history = Wx.History.Entry |> where([h], h.list_id in ^list_ids) |> order_by([h], h.created_at) |> Repo.all()

    data = %{
      format: @format,
      version: @version,
      exported_at: DateTime.utc_now(),
      user: Json.encode(Reads.user(user)),
      settings: encode(own.(Wx.Setting)),
      reminders: encode(own.(Wx.Reminder)),
      read_markers: encode(own.(Wx.ReadMarker)),
      list_preferences: encode(own.(Wx.ListPreference)),
      private_folders: encode(Reads.private_folders(user)),
      shared_folders: encode(Reads.shared_folders_by_ids(user, folder_ids)),
      list_memberships: encode(Enum.filter(memberships, &(&1.user_id == user.id))),
      folder_memberships: encode(Enum.filter(folder_memberships, &(&1.user_id == user.id))),
      lists: encode(lists),
      tasks: encode(tasks),
      subtasks: encode(children.(Wx.Subtask)),
      notes: encode(children.(Wx.Note)),
      comments: encode(comments),
      messages: encode(messages),
      files: encode(children.(Wx.Attachment)),
      item_links: encode(children.(Wx.ItemLink)),
      links: encode(children.(Wx.Link)),
      pages: encode(children.(Wx.Page)),
      history: Enum.map(history, &Map.take(&1, [:id, :entity, :entity_id, :list_id, :task_id, :actor_id, :via, :data, :created_at]))
    }

    people_ids =
      Enum.flat_map(tasks, &[&1.created_by_id, &1.assignee_id, &1.completed_by_id]) ++
        Enum.map(comments, & &1.author_id) ++ Enum.map(messages, & &1.author_id) ++ Enum.map(history, & &1.actor_id)

    people =
      from(u in User, where: u.id in ^Enum.uniq(Enum.reject(people_ids, &is_nil/1)), select: {u.id, %{name: u.name}})
      |> Repo.all()
      |> Map.new()

    Map.put(data, :people, people)
  end

  defp encode(rows), do: Enum.map(rows, &Json.encode/1)

  # ---- Restore ----

  @doc """
  Restores a backup (the path of a zip on disk) into this user's account.
  Returns counts of what came in, with `skipped` (counts) and `note` (a sentence
  for people) when something didn't, or `{:error, status, body}` for a file that
  isn't a backup. The zip is unpacked to a temporary folder and each file goes
  from there to storage, never whole into memory.
  """
  def restore(%User{} = user, zip) when is_binary(zip), do: alone(user, fn -> unpack(user, zip) end)

  @doc "`restore/2` for a caller that runs it in `alone/2` itself."
  def unpack(user, zip) do
    dir = temp_path("wx-restore")

    try do
      with {:ok, names} <- unzip(zip, dir) do
        one_here(fn ->
          with {:ok, data} <- account_json(dir) do
            files = for ~c"files/" ++ id <- names, into: %{}, do: {List.to_string(id), Path.join([dir, "files", List.to_string(id)])}
            {:ok, write(user, data, files)}
          end
        end)
      end
    after
      File.rm_rf(dir)
    end
  end

  # One account.json at a time is in this machine's memory. Another restore waits a while for
  # its turn (each try waits longer, up to 8 seconds).
  defp one_here(fun) do
    lock = {{__MODULE__, :restoring}, self()}

    if :global.set_lock(lock, [node()], Application.get_env(:wxnderlist, :restore_retries, 10)) do
      try do
        fun.()
      after
        :global.del_lock(lock, [node()])
      end
    else
      {:error, 429, %{error: "busy", message: "Another backup is being restored on this server. Try again in a few minutes."}}
    end
  end

  @max_upload 2_100_000_000
  @doc "The most a backup being restored may be (its zip)."
  def max_upload, do: Application.get_env(:wxnderlist, :max_backup_upload_bytes, @max_upload)

  # A small zip can unpack to gigabytes. Check what it says it holds, then what it really
  # holds (it can say anything), before unpacking it.
  @max_unzipped 3_000_000_000
  @max_entries 200_000

  # Only what a backup holds is unpacked: account.json and files/<id>.
  defp unzip(zip, dir) do
    not_a_backup = {:error, 422, %{error: "invalid", message: "That isn't a Wxnderlist backup (it isn't a zip)."}}
    max = Application.get_env(:wxnderlist, :max_unzipped_backup_bytes, @max_unzipped)
    archive = if File.regular?(zip), do: String.to_charlist(zip), else: :not_a_file

    with true <- is_list(archive),
         {:ok, [_comment | entries]} <- list_dir(archive),
         entries = for({:zip_file, name, info, _comment, offset, packed} <- entries, do: {name, elem(info, 1), offset, packed}),
         :ok <- if(length(entries) <= @max_entries and entries |> Enum.map(&elem(&1, 1)) |> Enum.sum() <= max, do: :ok, else: :too_big),
         :ok <- really_fits(zip, entries, max),
         names = for({name, _, _, _} <- entries, backup_entry?(name), do: name),
         :ok <- File.mkdir_p(dir),
         {:ok, _} <- :zip.unzip(archive, cwd: String.to_charlist(dir), file_list: names) do
      {:ok, names}
    else
      :too_big -> {:error, 413, %{error: "too_large", message: "That backup unpacks to more than #{size_text(max)}."}}
      :account_too_big -> {:error, 413, %{error: "too_large", message: "That backup's account.json is over #{size_text(max_account())}."}}
      _ -> not_a_backup
    end
  end

  # The zip's list of files, read in a process of its own that ends when it takes too much memory:
  # a zip can list millions of files, with long names, and say anything about how many.
  @max_list_words 50_000_000
  defp list_dir(archive) do
    words = Application.get_env(:wxnderlist, :max_backup_list_words, @max_list_words)
    {_, ref} = :erlang.spawn_opt(fn -> exit({:listed, :zip.list_dir(archive)}) end, [:monitor, max_heap_size: %{size: words, kill: true, error_logger: false}])

    receive do
      {:DOWN, ^ref, _, _, {:listed, list}} -> list
      {:DOWN, ^ref, _, _, :killed} -> :too_big
      {:DOWN, ^ref, _, _, _} -> :not_a_zip
    end
  end

  # Unpacks every entry without keeping any of it, and stops once there's more than `max`.
  defp really_fits(zip, entries, max) do
    {:ok, file} = :file.open(zip, [:read, :raw, :binary])

    try do
      Enum.reduce_while(entries, 0, fn {name, _size, offset, packed}, total ->
        account? = name == ~c"account.json"
        left = max - total

        case unpacked(file, offset, packed, if(account?, do: min(left, max_account()), else: left)) do
          n when is_integer(n) -> {:cont, total + n}
          :too_big when account? and left > 0 -> {:halt, :account_too_big}
          problem -> {:halt, problem}
        end
      end)
      |> then(&if(is_integer(&1), do: :ok, else: &1))
    after
      :file.close(file)
    end
  end

  # An entry's own header: 30 bytes, then its name and extra field, then its bytes, stored (0)
  # or deflated (8).
  defp unpacked(file, offset, packed, left) do
    case :file.pread(file, offset, 30) do
      {:ok, <<"PK", 3, 4, _::32, method::little-16, _::binary-size(16), name::little-16, extra::little-16>>} ->
        case method do
          0 -> if packed <= left, do: packed, else: :too_big
          8 -> inflated(file, offset + 30 + name + extra, packed, left)
          _ -> :not_a_backup
        end

      _ ->
        :not_a_backup
    end
  end

  @chunk 262_144
  defp inflated(file, from, packed, left) do
    z = :zlib.open()

    try do
      :zlib.inflateInit(z, -15)
      count(z, file, from, packed, 0, left)
    rescue
      ErlangError -> :not_a_backup
    after
      :zlib.close(z)
    end
  end

  defp count(_z, _file, _from, 0, total, _left), do: total

  defp count(z, file, from, packed, total, left) do
    with {:ok, bytes} <- :file.pread(file, from, min(packed, @chunk)),
         n when is_integer(n) <- drain(z, :zlib.safeInflate(z, bytes), total, left) do
      count(z, file, from + byte_size(bytes), packed - byte_size(bytes), n, left)
    else
      :too_big -> :too_big
      _ -> :not_a_backup
    end
  end

  defp drain(z, {more, out}, total, left) do
    total = total + IO.iodata_length(out)

    cond do
      total > left -> :too_big
      more == :continue -> drain(z, :zlib.safeInflate(z, []), total, left)
      true -> total
    end
  end

  defp backup_entry?(~c"account.json"), do: true
  defp backup_entry?(~c"files/" ++ id), do: List.to_string(id) =~ ~r/\A[A-Za-z0-9-]{1,64}\z/
  defp backup_entry?(_), do: false

  # Read in a process of its own that ends when it takes too much memory (as `list_dir/1`): short
  # items take many times their bytes once read. Real to-dos and history take about 10 times at
  # the most while they're read, pages far less, so this is some 160 MB of to-dos and history.
  @max_account_words 200_000_000
  defp account_json(dir) do
    words = Application.get_env(:wxnderlist, :max_backup_account_words, @max_account_words)
    read = fn -> exit({:read, read_account(dir)}) end
    {_, ref} = :erlang.spawn_opt(read, [:monitor, max_heap_size: %{size: words, kill: true, error_logger: false}])

    receive do
      {:DOWN, ^ref, _, _, {:read, result}} -> result
      {:DOWN, ^ref, _, _, :killed} -> {:error, 413, %{error: "too_large", message: "That backup holds too much to restore at once."}}
      {:DOWN, ^ref, _, _, _} -> {:error, 422, %{error: "invalid", message: "That isn't a Wxnderlist backup."}}
    end
  end

  defp read_account(dir) do
    with {:ok, json} <- File.read(Path.join(dir, "account.json")),
         {:ok, %{"format" => @format, "version" => v} = data} when v <= @version <- Jason.decode(json) do
      {:ok, data}
    else
      {:ok, %{"format" => @format}} -> {:error, 422, %{error: "invalid", message: "That backup is from a newer Wxnderlist; update this server first."}}
      _ -> {:error, 422, %{error: "invalid", message: "That isn't a Wxnderlist backup."}}
    end
  end

  # Every old id gets a fresh one, the same each time it's asked for; your old
  # user id is you here, and your old Inbox is your Inbox here.
  defp write(user, data, files) do
    me = get_in(data, ["user", "id"])
    inbox = Repo.get_by!(Wx.List, created_by_id: user.id, is_inbox: true)
    old_inbox = Enum.find_value(data["lists"], fn l -> l["is_inbox"] && l["created_by_id"] == me && l["id"] end)
    ids = :ets.new(:backup_ids, [:set, :private])
    if old_inbox, do: :ets.insert(ids, {old_inbox, inbox.id})
    :ets.insert(ids, {me, user.id})

    id = fn
      nil -> nil
      old -> case :ets.lookup(ids, old) do
               [{_, new}] -> new
               [] -> new = Wx.UUIDv7.generate(); :ets.insert(ids, {old, new}); new
             end
    end

    # What this account refused (a limit, say): {old id}, and nothing under it is tried.
    refused = :ets.new(:backup_refused, [:set, :private])
    refused? = fn old -> old != nil and :ets.member(refused, old) end
    known? = fn old -> old != nil and :ets.member(ids, old) and not refused?.(old) end
    people = data["people"] || %{}
    name = fn uid -> get_in(people, [uid, "name"]) || "Someone" end
    post = fn path, params -> Router.call("POST", path, params, user) end
    skip = fn acc, key, why ->
      acc |> Map.update(:skipped, %{key => 1}, &Map.update(&1, key, 1, fn n -> n + 1 end)) |> Map.update(:why, List.wrap(why), &Enum.uniq(&1 ++ List.wrap(why)))
    end

    # Counts what came in, and what didn't (with the server's reason).
    count = fn
      acc, key, _old, {:ok, _} -> Map.update(acc, key, 1, &(&1 + 1))
      acc, key, old, result ->
        if old, do: :ets.insert(refused, {old})
        skip.(acc, key, reason(result))
    end

    # A row on a to-do: not tried when the to-do was refused (counted as left out), and
    # passed over when its to-do isn't in the backup (it had been deleted).
    on_task = fn acc, key, row, write ->
      cond do
        refused?.(row["task_id"]) -> count.(acc, key, row["id"], :parent)
        known?.(row["task_id"]) -> write.(acc)
        true -> acc
      end
    end

    # Folders: yours, and shared ones (as yours).
    acc =
      Enum.reduce(data["private_folders"], %{}, fn f, acc ->
        count.(acc, :folders, f["id"], post.("private_folders", %{"id" => id.(f["id"]), "title" => f["title"], "sidebar_position" => f["sidebar_position"]}))
      end)

    folder_position = Map.new(data["folder_memberships"], &{&1["shared_folder_id"], &1["sidebar_position"]})

    acc =
      Enum.reduce(data["shared_folders"], acc, fn f, acc ->
        params = %{"id" => id.(f["id"]), "title" => f["title"], "sidebar_position" => folder_position[f["id"]] || "a0"}
        count.(acc, :folders, f["id"], post.("private_folders", params))
      end)

    # Lists (your Inbox's to-dos go into your Inbox here).
    membership = Map.new(data["list_memberships"], &{&1["list_id"], &1})

    acc =
      Enum.reduce(data["lists"], acc, fn l, acc ->
        if l["id"] == old_inbox do
          acc
        else
          m = membership[l["id"]] || %{}
          folder = m["private_folder_id"] || l["shared_folder_id"]

          params =
            %{"id" => id.(l["id"]), "membership_id" => Wx.UUIDv7.generate(), "title" => l["title"],
              "sidebar_position" => m["sidebar_position"] || l["position"] || "a0"}
            |> put_present("private_folder_id", if(known?.(folder), do: id.(folder)))

          count.(acc, :lists, l["id"], post.("lists", params))
        end
      end)

    lists_here = MapSet.new(data["lists"], & &1["id"])

    # To-dos.
    acc =
      Enum.reduce(data["tasks"], acc, fn t, acc ->
        if MapSet.member?(lists_here, t["list_id"]) and not refused?.(t["list_id"]) do
          completed = t["completed"] == true

          params =
            %{"id" => id.(t["id"]), "list_id" => id.(t["list_id"]), "title" => t["title"], "position" => t["position"],
              "starred" => t["starred"] == true, "kind" => t["kind"] || "todo", "url" => t["url"], "due_date" => t["due_date"]}
            |> Map.merge(if completed, do: %{}, else: %{"recurrence_type" => t["recurrence_type"], "recurrence_interval" => t["recurrence_interval"], "recurrence_days" => t["recurrence_days"], "recurrence_from" => t["recurrence_from"]})
            |> put_present("assignee_id", if(t["assignee_id"] == me, do: user.id))

          result = post.("tasks", params)

          acc = count.(acc, :tasks, t["id"], result)

          with true <- completed,
               {:ok, %{object: task}} <- result,
               {:error, _, _} = no <- Router.call("PUT", "tasks/#{task.id}", %{"revision" => task.revision, "completed" => true}, user) do
            skip.(acc, :completions, reason(no))
          else
            _ -> acc
          end
        else
          if refused?.(t["list_id"]), do: count.(acc, :tasks, t["id"], :parent), else: acc
        end
      end)

    task_here? = known?

    acc =
      Enum.reduce(data["subtasks"], acc, fn s, acc ->
        on_task.(acc, :subtasks, s, fn acc ->
          count.(acc, :subtasks, s["id"], post.("subtasks", %{"id" => id.(s["id"]), "task_id" => id.(s["task_id"]), "title" => s["title"], "completed" => s["completed"] == true, "position" => s["position"]}))
        end)
      end)

    acc =
      Enum.reduce(data["notes"], acc, fn n, acc ->
        on_task.(acc, :notes, n, fn acc ->
          params = Map.take(n, ~w(body plain_text checklist checklist_total checklist_done)) |> Map.merge(%{"id" => id.(n["id"]), "task_id" => id.(n["task_id"])})
          count.(acc, :notes, n["id"], post.("notes", params))
        end)
      end)

    acc =
      Enum.reduce(data["comments"], acc, fn c, acc ->
        on_task.(acc, :comments, c, fn acc ->
          text = if c["author_id"] == me, do: c["text"], else: "#{name.(c["author_id"])}: #{c["text"]}"
          count.(acc, :comments, c["id"], post.("comments", %{"id" => id.(c["id"]), "task_id" => id.(c["task_id"]), "text" => text}))
        end)
      end)

    # The lists' chats. A backup from before them has none; a server without them says so.
    acc =
      Enum.reduce(data["messages"] || [], acc, fn m, acc ->
        cond do
          refused?.(m["list_id"]) -> count.(acc, :messages, m["id"], :parent)
          not MapSet.member?(lists_here, m["list_id"]) -> acc
          not Wx.Messages.on?() -> count.(acc, :messages, m["id"], :no_chat)
          true ->
            text = if m["author_id"] == me, do: m["text"], else: "#{name.(m["author_id"])}: #{m["text"]}"
            count.(acc, :messages, m["id"], post.("messages", %{"id" => id.(m["id"]), "list_id" => id.(m["list_id"]), "text" => text, "answers_id" => if(known?.(m["answers_id"]), do: id.(m["answers_id"]))}))
        end
      end)

    acc =
      data["files"]
      |> Enum.filter(&(&1["state"] == "ready"))
      |> Enum.reduce(acc, fn f, acc ->
        on_task.(acc, :files, f, fn acc ->
          with path when is_binary(path) <- files[f["id"]] || :not_in_backup,
               {:ok, %{size: size}} <- File.stat(path),
               {:ok, %{object: file}} <- post.("files", %{"id" => id.(f["id"]), "task_id" => id.(f["task_id"]), "name" => f["name"], "content_type" => f["content_type"], "byte_size" => size}),
               :ok <- Wx.Storage.upload_from(storage_key(file.id), path, f["content_type"]) do
            count.(acc, :files, f["id"], Router.call("PUT", "files/#{file.id}", %{"revision" => file.revision, "state" => "ready"}, user))
          else
            no -> count.(acc, :files, f["id"], no)
          end
        end)
      end)

    acc =
      Enum.reduce(data["item_links"], acc, fn l, acc ->
        if task_here?.(l["task_id"]) and task_here?.(l["other_task_id"]),
          do: count.(acc, :links, l["id"], post.("item_links", %{"id" => id.(l["id"]), "task_id" => id.(l["task_id"]), "other_task_id" => id.(l["other_task_id"])})),
          else: acc
      end)

    # Links (a snapshot points at a file restored above).
    acc =
      Enum.reduce(data["links"] || [], acc, fn l, acc ->
        on_task.(acc, :web_links, l, fn acc ->
          params =
            Map.take(l, ~w(url title description image_url site_name position))
            |> Map.merge(%{"id" => id.(l["id"]), "task_id" => id.(l["task_id"])})
            |> put_present("snapshot_file_id", if(known?.(l["snapshot_file_id"]), do: id.(l["snapshot_file_id"])))

          count.(acc, :web_links, l["id"], post.("links", params))
        end)
      end)

    # Pages, last: their blocks point at subtasks, files, links and notes,
    # which have new ids here. The blocks are repointed in the same document
    # (so it keeps its history); blocks of rows that didn't come along go.
    acc =
      Enum.reduce(data["pages"] || [], acc, fn p, acc ->
        on_task.(acc, :pages, p, fn acc ->
          case Base.decode64(p["body"] || "") do
            {:ok, body} ->
              body = Wx.Pages.remap(body, fn old -> if known?.(old), do: id.(old) end)
              params = %{"id" => id.(p["id"]), "task_id" => id.(p["task_id"]), "body" => Base.encode64(body), "plain_text" => p["plain_text"] || ""}
              count.(acc, :pages, p["id"], post.("pages", params))

            :error ->
              count.(acc, :pages, p["id"], :unreadable)
          end
        end)
      end)

    # Settings, reminders still to come, list orders.
    existing = Wx.Setting |> where(user_id: ^user.id) |> Repo.all() |> Map.new(&{&1.key, &1})

    acc =
      Enum.reduce(data["settings"], acc, fn s, acc ->
        case existing[s["key"]] do
          nil -> count.(acc, :settings, nil, post.("settings", %{"id" => Wx.UUIDv7.generate(), "key" => s["key"], "value" => s["value"]}))
          here -> count.(acc, :settings, nil, Router.call("PUT", "settings/#{here.id}", %{"revision" => here.revision, "value" => s["value"]}, user))
        end
      end)

    now = DateTime.utc_now()

    acc =
      Enum.reduce(data["reminders"], acc, fn r, acc ->
        with true <- task_here?.(r["task_id"]),
             {:ok, at, _} <- DateTime.from_iso8601(r["remind_at"] || ""),
             :gt <- DateTime.compare(at, now) do
          count.(acc, :reminders, r["id"], post.("reminders", Map.merge(%{"id" => id.(r["id"]), "task_id" => id.(r["task_id"]), "remind_at" => r["remind_at"]}, Map.take(r, ~w(mode day_offset local_time time_zone)))))
        else
          _ -> acc
        end
      end)

    acc =
      Enum.reduce(data["list_preferences"], acc, fn p, acc ->
        if known?.(p["list_id"]) do
          order = for t <- p["manual_order"] || [], known?.(t), do: id.(t)
          read = if known?.(p["chat_read_through_id"]), do: id.(p["chat_read_through_id"])
          params = %{"id" => Wx.UUIDv7.generate(), "list_id" => id.(p["list_id"]), "sort" => p["sort"], "manual_order" => order, "group_by" => p["group_by"], "chat_read_through_id" => read}
          count.(acc, :list_orders, nil, post.("list_preferences", params))
        else
          acc
        end
      end)

    # Read markers last (they point at comments).
    Enum.each(data["read_markers"], fn m ->
      if task_here?.(m["task_id"]) and known?.(m["read_through_id"]),
        do: post.("read_markers", %{"id" => id.(m["id"]), "task_id" => id.(m["task_id"]), "read_through_id" => id.(m["read_through_id"])})
    end)

    # History isn't synced, so it's written as is, with ids mapped and others named.
    entries =
      for h <- data["history"] || [], known?.(h["entity_id"]) do
        actor = h["actor_id"]
        data_map = Map.new(h["data"] || %{}, fn {k, v} -> {k, if(is_binary(v) and known?.(v), do: id.(v), else: v)} end)
        data_map = if actor && actor != me, do: Map.put(data_map, "imported_actor", name.(actor)), else: data_map

        %{id: Wx.UUIDv7.generate(), entity: h["entity"], entity_id: id.(h["entity_id"]), list_id: id.(h["list_id"]),
          task_id: h["task_id"] && id.(h["task_id"]), actor_id: if(actor == me, do: user.id), data: data_map,
          created_at: parse_time(h["created_at"])}
      end

    entries |> Enum.chunk_every(500) |> Enum.each(&Repo.insert_all(Wx.History.Entry, &1))
    :ets.delete(ids)
    :ets.delete(refused)
    {why, acc} = Map.pop(acc, :why, [])
    acc |> Map.put(:history, length(entries)) |> put_present(:note, note(acc[:skipped], why))
  end

  # Why something wasn't restored, in the server's words. Its parent's reason is said once, for the parent.
  defp reason(:parent), do: nil
  defp reason(:not_in_backup), do: "Some files' contents weren't in the backup."
  defp reason(:no_chat), do: "This server doesn't have list chats."
  defp reason({:error, _status, %{message: message}}) when is_binary(message), do: message
  defp reason(_), do: "Something went wrong."

  # "Left out: 2 to-dos and 1 file. Your list is full." Every client shows it after the counts.
  @skipped [folders: "folder", lists: "list", tasks: "to-do", subtasks: "subtask", notes: "note", comments: "comment", messages: "message", files: "file", links: "link between to-dos",
            web_links: "link", pages: "page", settings: "setting", reminders: "reminder", list_orders: "list order"]
  defp note(nil, _why), do: nil

  defp note(skipped, why) do
    left = for {key, word} <- @skipped, n = skipped[key], do: "#{n} #{word}#{if n == 1, do: "", else: "s"}"
    open = skipped[:completions]

    [
      if(left != [], do: "Left out: #{Enum.join(left, ", ")}."),
      if(open, do: "#{open} completed to-do#{if open == 1, do: " is", else: "s are"} open here."),
      why |> Enum.take(3) |> Enum.join(" ")
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp parse_time(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} -> dt
      _ -> DateTime.utc_now()
    end
  end

  defp parse_time(_), do: DateTime.utc_now()
end
