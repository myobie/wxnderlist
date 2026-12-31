defmodule Wx.TighteningTest do
  @moduledoc "What the server refuses or tidies, whoever sends it: script addresses, made-up picture keys, endless text, backups."
  use Wx.DataCase, async: false

  import Wx.SyncHelpers
  alias Wx.Api.Router
  alias Wx.{Backup, UUIDv7}

  setup do
    ann = user!("ann")
    list = list!(ann, "Links")
    {:ok, ann: ann, list: list, task: task!(ann, list, "a to-do")}
  end

  defp put(user, path, row, params), do: Router.call("PUT", "#{path}/#{row.id}", Map.put(params, "revision", reload(row).revision), user)

  describe "addresses" do
    @scripts ["javascript:alert(1)", " JavaScript:alert(1)", "java\nscript:alert(1)", "\u0001javascript:alert(1)", "data:text/html,x", "vbscript:x", "file:///etc/passwd"]

    test "a link item can't hold a script or a file on one computer, made or changed", c do
      item = fn url -> Router.call("POST", "tasks", %{"id" => UUIDv7.generate(), "list_id" => c.list.id, "title" => "x", "kind" => "link", "url" => url}, c.ann) end

      for url <- @scripts do
        assert {:error, 422, %{fields: %{url: ["can't be a script" <> _]}}} = item.(url)
        assert {:error, 422, _} = Router.call("POST", "links", %{"id" => UUIDv7.generate(), "task_id" => c.task.id, "url" => url, "position" => "a0"}, c.ann)
      end

      for url <- ["https://example.com/a?b=javascript:", "message://%3Ca@example.com%3E", "mailto:ann@example.com", "tel:123"], do: assert({:ok, _} = item.(url))

      {:ok, %{object: %{id: id}}} = item.("https://example.com")
      assert {:error, 422, _} = put(c.ann, "tasks", Wx.Repo.get!(Wx.Task, id), %{"url" => "javascript:alert(1)"})
      assert Wx.Repo.get!(Wx.Task, id).url == "https://example.com"
    end
  end

  describe "text" do
    test "a page's and a note's plain text, and a file's new name, have a limit", c do
      Application.put_env(:wxnderlist, :limits, %{document_bytes: 1000})
      on_exit(fn -> Application.delete_env(:wxnderlist, :limits) end)
      body = Base.encode64("x")
      long = String.duplicate("x", 1001)

      for path <- ["pages", "notes"] do
        params = %{"id" => UUIDv7.generate(), "task_id" => c.task.id, "body" => body}
        assert {:error, 422, _} = Router.call("POST", path, Map.put(params, "plain_text", long), c.ann)
        assert {:ok, _} = Router.call("POST", path, Map.put(params, "plain_text", "short"), c.ann)
      end

      {:ok, %{object: %{id: id}}} = Router.call("POST", "files", %{"id" => UUIDv7.generate(), "task_id" => c.task.id, "name" => "a.txt", "content_type" => "text/plain", "byte_size" => 1}, c.ann)
      file = Wx.Repo.get!(Wx.Attachment, id)
      assert {:error, 422, _} = put(c.ann, "files", file, %{"name" => long})
      assert {:ok, _} = put(c.ann, "files", file, %{"name" => String.duplicate("x", 1000)})
    end
  end

  test "a profile picture is one the server made a place for", c do
    ours = "avatars/#{c.ann.id}/#{UUIDv7.generate()}"
    valid? = &Wx.User.changeset(c.ann, %{"avatar_key" => &1}).valid?
    assert valid?.(ours)
    assert valid?.(nil)

    for key <- ["avatars/#{c.ann.id}/", "avatars/#{c.ann.id}/x", "avatars/#{c.ann.id}/../#{user!("bob").id}/x", ours <> "/x", ours <> "\n", "avatars/#{user!("eve").id}/#{UUIDv7.generate()}"],
        do: refute(valid?.(key), inspect(key))
  end

  test "a download's name keeps its accents, and nothing in it can add to the header" do
    assert Wx.Storage.disposition("Überplan.pdf") == ~s(attachment; filename="_berplan.pdf"; filename*=UTF-8''%C3%9Cberplan.pdf)
    assert Wx.Storage.disposition("a\"b\r\nX: y.txt") == ~s(attachment; filename="a_b__X_ y.txt"; filename*=UTF-8''a%22b%0D%0AX%3A%20y.txt)

    before = Application.get_all_env(:ex_aws)
    Application.put_all_env(ex_aws: [access_key_id: "test", secret_access_key: "test"])
    on_exit(fn -> for k <- [:access_key_id, :secret_access_key], do: if(before[k], do: Application.put_env(:ex_aws, k, before[k]), else: Application.delete_env(:ex_aws, k)) end)
    {:ok, url} = Wx.Storage.S3.download_url("k", "Überplan.pdf")
    assert URI.decode_query(URI.parse(url).query)["response-content-disposition"] == Wx.Storage.disposition("Überplan.pdf")
  end

  describe "backups" do
    test "one at a time for each person", c do
      test = self()

      busy =
        spawn_link(fn ->
          Backup.alone(c.ann, fn -> send(test, :started); receive(do: (:stop -> :ok)) end)
          send(test, :finished)
        end)

      assert_receive :started
      assert {:error, 429, %{message: message}} = Backup.export(c.ann)
      assert message =~ "already"
      assert {:error, 429, _} = Backup.restore(c.ann, "/nothing")
      assert {:ok, zip, []} = Backup.export(user!("bob"))
      File.rm(zip)
      send(busy, :stop)
      assert_receive :finished
      assert {:ok, zip, []} = Backup.export(c.ann)
      File.rm(zip)
    end

    test "account.json has a limit, for making one and restoring one", c do
      {:ok, zip, []} = Backup.export(c.ann)
      Application.put_env(:wxnderlist, :max_backup_account_bytes, 1000)
      on_exit(fn -> Application.delete_env(:wxnderlist, :max_backup_account_bytes); File.rm(zip) end)
      assert {:error, 413, %{message: "That backup's account.json is over" <> _}} = Backup.restore(user!("bob"), zip)
      assert {:error, 413, %{error: "too_large"}} = Backup.export(c.ann)
    end

    test "what a stopped server left half-made is deleted later; anything newer, and anyone else's, stays" do
      names = for prefix <- ["wx-backup-", "wx-restore-", "wx-upload-", "wx-import-", "wx-mcp-file-", "other-"], age <- [:old, :new], do: {Path.join(System.tmp_dir!(), "#{prefix}#{UUIDv7.generate()}"), prefix, age}
      on_exit(fn -> for {path, _, _} <- names, do: File.rm_rf(path) end)

      for {path, _, age} <- names do
        File.mkdir_p!(path)
        File.write!(Path.join(path, "account.json"), "{}")
        if age == :old, do: File.touch!(path, System.os_time(:second) - 7 * 3600)
      end

      Backup.sweep_leftovers()
      left = for {path, prefix, age} <- names, File.exists?(path), do: {prefix, age}
      assert Enum.sort(left) == Enum.sort([{"wx-backup-", :new}, {"wx-restore-", :new}, {"wx-upload-", :new}, {"wx-import-", :new}, {"wx-mcp-file-", :new}, {"other-", :old}, {"other-", :new}])
    end
  end
end
