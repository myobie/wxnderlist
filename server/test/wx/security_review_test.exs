defmodule Wx.SecurityReviewTest do
  @moduledoc """
  Paths around a permission or a limit, kept closed. (The pages that confirm links are in
  WxWeb.ConfirmLinksTest.)
  """
  # Not async: some change limits and rates in the app env.
  use Wx.DataCase, async: false

  import Wx.SyncHelpers
  alias Wx.{Accounts, Repo, UUIDv7}
  alias Wx.Api.Router

  defp agent!(owner) do
    {:ok, %{agent: agent}} = Router.call("POST", "agents", %{"name" => "Helper"}, owner)
    Repo.get!(Wx.User, agent.id)
  end

  defp guest! do
    {:ok, guest} = Accounts.create_user(%{"email" => "guest-#{UUIDv7.generate()}@guests.wxnderlist.invalid", "name" => "Guest"})
    guest
  end

  defp with_limits(limits, fun) do
    Application.put_env(:wxnderlist, :limits, limits)

    try do
      fun.()
    after
      Application.delete_env(:wxnderlist, :limits)
    end
  end

  # Rate overrides on top of config/test.exs's, for one test.
  defp with_rates(overrides, fun) do
    before = Application.get_env(:wxnderlist, :rates)
    Application.put_env(:wxnderlist, :rates, Map.merge(before || %{}, overrides, fn _action, a, b -> Map.merge(a, b) end))

    try do
      fun.()
    after
      Application.put_env(:wxnderlist, :rates, before)
    end
  end

  describe "an editor's own agent" do
    test "joins without the invite right, whatever the request says, so it can't invite for them" do
      owner = user!("owner")
      editor = user!("editor")
      stranger = user!("stranger")
      list = list!(owner, "Owner's list")
      share!(owner, list, editor, "editor")
      assert {:error, 403, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => stranger.email}, editor)

      agent = agent!(editor)

      assert {:ok, %{object: m}} =
               Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "agent_id" => agent.id, "role" => "editor", "can_invite" => true}, editor)

      refute m.can_invite
      assert {:error, 403, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => stranger.email}, agent)
      refute Wx.Sync.Reads.readable_list?(stranger, list.id)
    end

    test "in a shared folder too" do
      owner = user!("owner")
      editor = user!("editor")
      {:ok, %{object: folder}} = Router.call("POST", "shared_folders", %{"id" => UUIDv7.generate(), "membership_id" => UUIDv7.generate(), "title" => "Team"}, owner)
      {:ok, %{object: fm}} = Router.call("POST", "folder_memberships", %{"id" => UUIDv7.generate(), "shared_folder_id" => folder.id, "email" => editor.email, "role" => "editor"}, owner)
      {:ok, _} = Router.call("PUT", "folder_memberships/#{fm.id}", %{"revision" => fm.revision, "status" => "accepted"}, editor)
      agent = agent!(editor)

      assert {:ok, %{object: m}} =
               Router.call("POST", "folder_memberships", %{"id" => UUIDv7.generate(), "shared_folder_id" => folder.id, "agent_id" => agent.id, "can_invite" => true}, editor)

      refute m.can_invite
    end

    test "never above the one adding it; and only managers give people the invite right" do
      owner = user!("owner")
      commenter = user!("commenter")
      list = list!(owner)
      share!(owner, list, commenter, "commenter")
      assert {:error, 403, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "agent_id" => agent!(commenter).id, "role" => "viewer"}, commenter)

      # An editor given the old invite right can invite, but can't pass that right on.
      editor = user!("editor")
      share!(owner, list, editor, "editor")
      m = membership!(editor, list)
      {:ok, _} = Router.call("PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "can_invite" => true}, owner)
      assert {:ok, %{object: invited}} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => user!("cat").email, "can_invite" => true}, editor)
      refute invited.can_invite
      assert {:ok, %{object: by_owner}} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => user!("dan").email, "can_invite" => true}, owner)
      assert by_owner.can_invite
    end
  end

  describe "guests" do
    test "can't make agents" do
      guest = guest!()
      assert {:error, 422, %{message: "Add your email" <> _}} = Router.call("POST", "agents", %{"name" => "Helper"}, guest)
    end

    test "can't share through an agent made before (its owner is checked)" do
      guest = guest!()
      victim = user!("victim")
      id = UUIDv7.generate()
      {:ok, agent} = Accounts.create_user(%{"email" => "agent-#{id}@agents.wxnderlist.invalid", "name" => "Old"})
      Repo.update_all(from(u in Wx.User, where: u.id == ^agent.id), set: [kind: "agent", owner_id: guest.id])
      agent = Repo.get!(Wx.User, agent.id)

      {:ok, %{object: folder}} = Router.call("POST", "shared_folders", %{"id" => UUIDv7.generate(), "membership_id" => UUIDv7.generate(), "title" => "You won"}, agent)
      assert {:error, 422, _} = Router.call("POST", "folder_memberships", %{"id" => UUIDv7.generate(), "shared_folder_id" => folder.id, "email" => victim.email}, agent)
      list = list!(agent, "Prize")
      assert {:error, 422, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => victim.email}, agent)
    end
  end

  describe "file sizes" do
    setup do
      ann = user!("ann")
      list = list!(ann)
      %{ann: ann, task: task!(ann, list)}
    end

    defp file(task, size), do: %{"id" => UUIDv7.generate(), "task_id" => task.id, "name" => "a.bin", "content_type" => "application/octet-stream", "byte_size" => size}

    test "a size that isn't a whole number is refused, so it can't skip the limits or the rate", %{ann: ann, task: task} do
      for size <- ["5000000000", 5.0e9, -1, nil] do
        assert {:error, 422, _} = Router.request("POST", "files", file(task, size), ann), inspect(size)
      end

      assert {:error, 422, %{message: "Files can be up to" <> _}} = Router.request("POST", "files", file(task, 5_000_000_000), ann)
    end

    test "the upload URL takes exactly the declared size", %{ann: ann, task: task} do
      assert {:ok, %{upload_url: url}} = Router.call("POST", "files", file(task, 12), ann)
      assert url =~ "content-length=12"
    end

    test "S3 signs the size and gives 15 minutes" do
      keys = for k <- [:access_key_id, :secret_access_key], do: {k, Application.get_env(:ex_aws, k)}
      Application.put_env(:ex_aws, :access_key_id, "test-key")
      Application.put_env(:ex_aws, :secret_access_key, "test-secret")
      on_exit(fn -> for {k, v} <- keys, do: if(v, do: Application.put_env(:ex_aws, k, v), else: Application.delete_env(:ex_aws, k)) end)
      {:ok, url} = Wx.Storage.S3.upload_url("files/x", "text/plain", 1234)
      query = url |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert query["X-Amz-Expires"] == "900"
      assert "content-length" in String.split(query["X-Amz-SignedHeaders"], ";")
    end

    test "a ready file never goes back to pending (its upload would start again)", %{ann: ann, task: task} do
      {:ok, %{object: f}} = Router.call("POST", "files", file(task, 3), ann)
      Wx.Storage.Memory.put("files/#{f.id}", "abc")
      {:ok, %{object: f}} = Router.call("PUT", "files/#{f.id}", %{"revision" => f.revision, "state" => "ready"}, ann)
      assert {:error, 422, _} = Router.call("PUT", "files/#{f.id}", %{"revision" => f.revision, "state" => "pending"}, ann)
      assert Repo.get!(Wx.Attachment, f.id).state == "ready"
    end
  end

  describe "profile pictures" do
    test "need a size up to 10 MB, count toward uploads, and are checked again when set" do
      ann = user!("ann")
      assert {:error, {:invalid, _}} = Accounts.avatar_upload(ann, ann.id, "image/png", nil)
      assert {:error, {:invalid, _}} = Accounts.avatar_upload(ann, ann.id, "image/png", "9")
      assert {:error, {:invalid, "A picture can be up to 10 MB."}} = Accounts.avatar_upload(ann, ann.id, "image/png", 10_000_001)
      assert {:ok, %{upload_url: url, key: key}} = Router.request("POST", "users/#{ann.id}/avatar", %{"content_type" => "image/png", "byte_size" => 5}, ann)
      assert url =~ "content-length=5"

      # Bigger bytes than a picture may be (put there some other way): not set.
      Wx.Storage.Memory.put(key, :binary.copy("x", 10_000_001))
      assert {:error, {:invalid, "A picture can be up to 10 MB."}} = Accounts.update_profile(ann, ann.id, %{"revision" => reload(ann).revision, "avatar_key" => key})

      with_rates(%{upload_bytes: %{person: %{seconds: 86_400, max: 16}}}, fn ->
        assert {:ok, _} = Router.request("POST", "users/#{ann.id}/avatar", %{"content_type" => "image/png", "byte_size" => 6}, ann)
        assert {:error, 429, _} = Router.request("POST", "users/#{ann.id}/avatar", %{"content_type" => "image/png", "byte_size" => 6}, ann)
      end)
    end

    test "an upload that's never used is deleted after two days; one in use stays" do
      ann = user!("ann")
      {:ok, %{key: used}} = Accounts.avatar_upload(ann, ann.id, "image/png", 3)
      {:ok, %{key: unused}} = Accounts.avatar_upload(ann, ann.id, "image/png", 3)
      for key <- [used, unused], do: Wx.Storage.Memory.put(key, "one")
      {:ok, _} = Accounts.update_profile(ann, ann.id, %{"revision" => reload(ann).revision, "avatar_key" => used})

      # Not yet: it may still be on its way.
      Wx.Storage.Deletions.run()
      assert Wx.Storage.Memory.get(unused) == "one"
      assert Wx.Storage.Deletions.waiting().count == 0

      Repo.update_all(from(d in Wx.Storage.Deletions, where: d.key in ^[used, unused]), set: [due_at: DateTime.add(DateTime.utc_now(), -1)])
      Wx.Storage.Deletions.run()
      assert Wx.Storage.Memory.get(unused) == nil and Wx.Storage.Memory.get(used) == "one"
    end

    test "a new one sends the old one's bytes to be deleted" do
      ann = user!("ann")
      {:ok, %{key: first}} = Accounts.avatar_upload(ann, ann.id, "image/png", 3)
      Wx.Storage.Memory.put(first, "one")
      {:ok, _} = Accounts.update_profile(ann, ann.id, %{"revision" => reload(ann).revision, "avatar_key" => first})
      {:ok, %{key: second}} = Accounts.avatar_upload(ann, ann.id, "image/png", 3)
      Wx.Storage.Memory.put(second, "two")
      {:ok, _} = Accounts.update_profile(ann, ann.id, %{"revision" => reload(ann).revision, "avatar_key" => second})

      assert Repo.get(Wx.Storage.Deletions, first)
      refute Repo.get(Wx.Storage.Deletions, second)
      Wx.Storage.Deletions.run([first])
      assert Wx.Storage.Memory.get(first) == nil and Wx.Storage.Memory.get(second) == "two"
    end
  end

  describe "an agent's list for someone" do
    test "goes straight into its own person's sidebar; anyone else is invited, and it counts as an invitation" do
      ann = user!("ann")
      bob = user!("bob")
      house = list!(ann, "House")
      share!(ann, house, bob)
      claude = agent!(ann)
      {:ok, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => house.id, "agent_id" => claude.id}, ann)

      assert {:ok, %{list: mine, invited: false}} = Wx.Agents.make_list_for(claude, ann.id, "Ann's")
      assert %{role: "owner", status: "accepted"} = Repo.get_by!(Wx.ListMembership, list_id: mine.id, user_id: ann.id)

      assert {:ok, %{list: theirs, invited: true}} = Wx.Agents.make_list_for(claude, bob.id, "Bob's")
      assert %{role: "owner", status: "pending"} = m = Repo.get_by!(Wx.ListMembership, list_id: theirs.id, user_id: bob.id)
      refute Enum.any?(Wx.Web.readable_lists(bob), &(&1.id == theirs.id))

      # Accepting is Bob's, and checks his list limit.
      with_limits(%{lists_per_person: length(Wx.Web.readable_lists(bob))}, fn ->
        assert {:error, 422, _} = Router.call("PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, bob)
      end)

      assert {:ok, _} = Router.call("PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, bob)

      # Never more waiting than anyone may send him.
      with_limits(%{invitations_per_person: 0}, fn ->
        assert {:error, "They have too many invitations" <> _} = Wx.Agents.make_list_for(claude, bob.id, "Spam")
      end)
    end
  end

  test "link previews keep only so much of what a page says" do
    long = String.duplicate("x", 5_000)
    url = "https://example.com/#{UUIDv7.generate()}"
    Wx.LinkPreview.put(url, %{title: long, description: long, image: "https://example.com/" <> long, icon: "https://example.com/i.png"})
    kept = Wx.LinkPreview.cached(url)
    assert String.length(kept.title) == 300 and String.length(kept.description) == 1000
    assert kept.image == nil and kept.icon == "https://example.com/i.png"

    # An address too long to be one isn't kept at all.
    long_url = "https://example.com/" <> long
    Wx.LinkPreview.put(long_url, %{title: "t", description: nil, image: nil, icon: nil})
    assert Wx.LinkPreview.cached(long_url) == nil
  end

  describe "blocking and reporting" do
    test "name and email only for someone you share or shared something with" do
      me = user!("me")
      other = user!("other")
      assert {:ok, %{objects: []}} = Router.call("GET", "users", %{"ids" => [other.id]}, me)
      assert {:ok, %{object: block}} = Router.call("POST", "blocks", %{"id" => UUIDv7.generate(), "blocked_user_id" => other.id}, me)
      assert block.blocked_email == nil and block.blocked_name == nil
      assert WxWeb.Reporting.target(me, %{"kind" => "person", "id" => other.id}) == nil

      # Someone who was on a list with me (they've left): known.
      friend = user!("friend")
      list = list!(me, "Ours")
      share!(me, list, friend)
      m = membership!(friend, list)
      {:ok, _} = Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => m.revision}, friend)
      assert {:ok, %{object: block}} = Router.call("POST", "blocks", %{"id" => UUIDv7.generate(), "blocked_user_id" => friend.id}, me)
      assert block.blocked_email == friend.email
      assert %{name: "friend" <> _} = WxWeb.Reporting.target(me, %{"kind" => "person", "id" => friend.id})
    end

    test "a comment is reported only by someone who can read it" do
      ann = user!("ann")
      list = list!(ann)
      task = task!(ann, list)
      {:ok, %{object: comment}} = Router.call("POST", "comments", %{"id" => UUIDv7.generate(), "task_id" => task.id, "text" => "hi"}, ann)
      assert WxWeb.Reporting.target(user!("eve"), %{"kind" => "comment", "id" => comment.id}) == nil
    end
  end

  test "restoring deleted to-dos stops at tasks_per_list" do
    with_limits(%{tasks_per_list: 3}, fn ->
      owner = user!("owner")
      list = list!(owner, "Full")
      tasks = for i <- 1..3, do: task!(owner, list, "t#{i}")
      for t <- tasks, do: {:ok, _} = Router.call("DELETE", "tasks/#{t.id}", %{"revision" => reload(t).revision}, owner)
      for i <- 4..6, do: task!(owner, list, "t#{i}")
      assert {:error, 422, %{message: "This list is full" <> _}} = Router.call("POST", "tasks/#{hd(tasks).id}/restore", %{}, owner)
      assert Repo.aggregate(from(t in Wx.Task, where: t.list_id == ^list.id and is_nil(t.deleted_at)), :count) == 3
    end)
  end

  test "whether an address is on another account is answered only within the add-email rate" do
    ann = user!("ann")
    bob = user!("bob")
    with_rates(%{sign_in_email: %{person: %{seconds: 3600, max: 1}}}, fn ->
      assert {:error, {:invalid, "That email is already on another account."}} = Wx.UserEmails.start(ann, bob.email)
      assert {:error, {:rate_limited, :sign_in_email, _}} = Wx.UserEmails.start(ann, bob.email)
    end)
  end

  describe "email codes" do
    test "are six digits from the strong random source" do
      codes = for _ <- 1..200, do: Wx.SignIn.code()
      assert Enum.all?(codes, &Regex.match?(~r/^\d{6}$/, &1))
      assert length(Enum.uniq(codes)) > 190
    end

    test "20 wrong in a day and no code works for that address until the day has passed, but an emailed link does" do
      email = "guessed-#{UUIDv7.generate()}@example.com"

      for _ <- 1..4 do
        {:ok, %{code: code}} = Wx.SignIn.start(email)
        wrong = if code == "000000", do: "111111", else: "000000"
        for _ <- 1..5, do: assert({:error, {:wrong_code, _}} = Wx.SignIn.finish(email, wrong))
      end

      # What needs a code (a guest adding an address) is refused; signing in gets a link alone.
      assert {:error, :rate_limited} = Wx.SignIn.start(email, code_needed: true)
      assert {:ok, %{code: nil, link: link, sent: true, link_only: true}} = Wx.SignIn.start(email)
      assert_receive {:email, %{subject: "Your Wxnderlist sign-in link", text_body: body}}
      assert body =~ "/sign_in/#{link}" and not (body =~ ~r/code is/)
      assert {:ok, %{user: %{email: ^email}}} = Wx.SignIn.finish_link(link)
      # (Earlier requests don't count toward the hour's five.)
      Repo.update_all(from(r in Wx.SignIn.Request, where: r.email == ^email), set: [created_at: DateTime.add(DateTime.utc_now(), -7200)])
      # Even a code made another way (a signed-in device's) doesn't work today.
      {:ok, code} = Wx.SignIn.code_for(%Wx.User{email: email})
      assert {:error, :expired} = Wx.SignIn.finish(email, code)
    end
  end

  describe "someone else asking for codes to your address" do
    test "can't keep you out: when the last one stops working there's a new one, and Add a Device still works" do
      ann = user!("ann")
      rates = %{sign_in_email: %{email: %{seconds: 600, max: 100}}, device_code: %{person: %{seconds: 3600, max: 5}}}

      with_rates(rates, fn ->
        for _ <- 1..5, do: {:ok, _} = Wx.SignIn.start(ann.email)
        assert {:error, :rate_limited} = Wx.SignIn.start(ann.email)
        assert {:ok, %{code: _}} = Wx.SignIn.for_device(ann)

        Repo.update_all(from(r in Wx.SignIn.Request, where: r.email == ^ann.email), set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])
        assert {:ok, %{code: code}} = Wx.SignIn.start(ann.email)
        assert {:error, :rate_limited} = Wx.SignIn.start(ann.email)
        assert {:ok, _} = Wx.SignIn.finish(ann.email, code)
      end)
    end
  end

  test "codes are limited by network too, and an IPv6 home is one network" do
    with_rates(%{sign_in_code: %{network: %{seconds: 3600, max: 2}}}, fn ->
      net = for _ <- 1..4, do: :rand.uniform(0xFFFF)
      ip = fn last -> List.to_tuple(net ++ [0, 0, 0, last]) end
      try_code = &Wx.SignIn.finish("nobody-#{UUIDv7.generate()}@example.com", "123456", ip: &1)
      assert {:error, :expired} = try_code.(ip.(1))
      assert {:error, :expired} = try_code.(ip.(2))
      assert {:error, {:rate_limited, :sign_in_code, _}} = try_code.(ip.(3))
    end)

    assert Wx.Rates.network({0, 0, 0, 0, 0, 0xFFFF, 0xC000, 0x0214}) == {192, 0, 2, 20}
  end

  test "an agent's token can't add another way to sign in" do
    agent = agent!(user!("ann"))

    for {path, params} <- [{"emails", %{"email" => "x@example.com"}}, {"apple_link", %{"identity_token" => "x"}}, {"sign_in_code", %{}}, {"email_code", %{"email" => "x@example.com"}}] do
      assert {:error, 403, _} = Router.call("POST", "users/#{agent.id}/#{path}", params, agent)
    end

    assert {:error, 403, _} = Router.call("DELETE", "users/#{agent.id}/apple_link", %{}, agent)
    # Nor anyone someone else's.
    ann = user!("ann") |> Ecto.Changeset.change(apple_sub: "ann-apple") |> Wx.Repo.update!()
    assert {:error, _, _} = Router.call("DELETE", "users/#{ann.id}/apple_link", %{}, user!("bob"))
    assert Wx.Repo.get!(Wx.User, ann.id).apple_sub
  end

  test "a list's history doesn't follow a to-do to a list its reader can't see" do
    ann = user!("ann")
    bob = user!("bob")
    shared = list!(ann, "Trip")
    share!(ann, shared, bob)
    task = task!(ann, shared, "Pack")
    private = list!(ann, "Mine")
    {:ok, _} = Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "list_id" => private.id}, ann)
    {:ok, _} = Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "title" => "Surprise for Bob", "completed" => true}, ann)

    {:ok, entries} = Wx.History.for_list(bob, shared.id)
    assert [%{task_title: "Pack", task_done: false, task_comments: 0} | _] = Enum.filter(entries, &(&1.task_id == task.id))
    refute inspect(entries) =~ "Surprise"
    {:ok, mine} = Wx.History.for_list(ann, shared.id)
    assert Enum.any?(mine, &(&1.task_title == "Surprise for Bob"))
  end

  test "an invite link stops working when its maker no longer manages the list" do
    owner = user!("owner")
    admin = user!("admin")
    list = list!(owner)
    share!(owner, list, admin, "admin")
    {:ok, %{link: link}} = Router.call("POST", "invite_links", %{"list_id" => list.id}, admin)
    assert {:ok, %{title: _}} = Wx.InviteLinks.peek(link.token)

    m = membership!(admin, list)
    {:ok, _} = Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => m.revision}, owner)
    assert {:error, :not_found} = Wx.InviteLinks.peek(link.token)
    assert {:error, :not_found} = Wx.InviteLinks.join(admin, link.token)
    assert {:error, :not_found} = Wx.InviteLinks.join(user!("cat"), link.token)
    refute Wx.Sync.Reads.readable_list?(admin, list.id)
    # The owner sees no link to share (it doesn't work): they make a new one.
    assert {:ok, %{link: nil}} = Router.call("GET", "invite_links", %{"list_id" => list.id}, owner)
  end

  for {kind, path, key} <- [{"list", "list_memberships", "list_id"}, {"shared folder", "folder_memberships", "shared_folder_id"}] do
    describe "a #{kind}'s invite link" do
      setup do
        owner = user!("owner")

        id =
          if unquote(key) == "list_id" do
            list!(owner).id
          else
            {:ok, %{object: folder}} = Router.call("POST", "shared_folders", %{"id" => UUIDv7.generate(), "title" => "Family", "membership_id" => UUIDv7.generate()}, owner)
            folder.id
          end

        {:ok, %{link: link}} = Router.call("POST", "invite_links", %{unquote(key) => id}, owner)
        %{owner: owner, id: id, link: link}
      end

      defp join!(unquote(path), id, owner, user, role) do
        {:ok, %{object: m}} = Router.call("POST", unquote(path), %{"id" => UUIDv7.generate(), unquote(key) => id, "email" => user.email, "role" => role}, owner)
        {:ok, %{object: m}} = Router.call("PUT", "#{unquote(path)}/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, user)
        m
      end

      defp change(unquote(path) = path, method, m, params, by) do
        {:ok, %{objects: [now]}} = Router.call("GET", path, %{"ids" => [m.id]}, by)
        Router.call(method, "#{path}/#{m.id}", Map.put(params, "revision", now.revision), by)
      end

      test "turns off when someone who could see it is removed, or no longer manages", %{owner: owner, id: id, link: link} do
        admin = user!("admin")
        m = join!(unquote(path), id, owner, admin, "admin")
        assert {:ok, %{link: %{token: seen}}} = Router.call("GET", "invite_links", %{unquote(key) => id}, admin)
        assert seen == link.token

        {:ok, _} = change(unquote(path), "DELETE", m, %{}, owner)
        assert {:error, 404, _} = Router.call("POST", "invite_links/join", %{"token" => seen}, admin)
        # Not with another account of theirs either; and the owner sees it's off.
        assert {:error, :not_found} = Wx.InviteLinks.peek(seen)
        assert {:ok, %{link: nil}} = Router.call("GET", "invite_links", %{unquote(key) => id}, owner)
        assert Enum.any?(Wx.Security.events(owner), &(&1.kind == "invite_link_turned_off"))

        {:ok, %{link: link}} = Router.call("POST", "invite_links", %{unquote(key) => id}, owner)
        m = join!(unquote(path), id, owner, admin, "admin")
        {:ok, _} = change(unquote(path), "PUT", m, %{"role" => "editor"}, owner)
        assert {:error, :not_found} = Wx.InviteLinks.peek(link.token)
      end

      test "turns off when someone who joined by it is removed: they have it too", %{owner: owner, id: id, link: link} do
        cat = user!("cat")
        {:ok, _} = Router.call("POST", "invite_links/join", %{"token" => link.token}, cat)
        {:ok, %{objects: members}} = Router.call("GET", unquote(path), %{unquote(key) => id}, owner)
        {:ok, _} = change(unquote(path), "DELETE", Enum.find(members, &(&1.user_id == cat.id)), %{}, owner)
        assert {:error, 404, _} = Router.call("POST", "invite_links/join", %{"token" => link.token}, cat)
      end

      test "stays for everything else: someone leaving, an invitation cancelled, an agent removed, other role changes", %{owner: owner, id: id, link: link} do
        admin = user!("admin")
        {:ok, _} = change(unquote(path), "DELETE", join!(unquote(path), id, owner, admin, "admin"), %{}, admin)

        {:ok, %{object: pending}} = Router.call("POST", unquote(path), %{"id" => UUIDv7.generate(), unquote(key) => id, "email" => user!("eve").email, "role" => "admin"}, owner)
        {:ok, _} = change(unquote(path), "DELETE", pending, %{}, owner)

        {:ok, %{object: helper}} = Router.call("POST", unquote(path), %{"id" => UUIDv7.generate(), unquote(key) => id, "agent_id" => agent!(owner).id}, owner)
        {:ok, _} = change(unquote(path), "DELETE", helper, %{}, owner)

        ed = join!(unquote(path), id, owner, user!("ed"), "editor")
        {:ok, _} = change(unquote(path), "PUT", ed, %{"role" => "viewer"}, owner)
        {:ok, _} = change(unquote(path), "PUT", ed, %{"role" => "admin"}, owner)
        {:ok, _} = change(unquote(path), "PUT", ed, %{"role" => "owner"}, owner)
        assert {:ok, %{link: %{token: token}}} = Router.call("GET", "invite_links", %{unquote(key) => id}, owner)
        assert token == link.token
      end

      test "turning off one that's already off is fine (Stop Sharing removes everyone, then turns it off); changing its role isn't", %{owner: owner, link: link} do
        assert {:ok, _} = Router.call("DELETE", "invite_links/#{link.id}", %{}, owner)
        assert {:ok, %{link: nil}} = Router.call("DELETE", "invite_links/#{link.id}", %{}, owner)
        assert {:error, 403, _} = Router.call("DELETE", "invite_links/#{link.id}", %{}, user!("cat"))
        assert {:error, 404, _} = Router.call("PUT", "invite_links/#{link.id}", %{"role" => "viewer"}, owner)
      end
    end
  end

  test "a push device's token is hex, as Apple's are, so it can't be anything else in the address it's sent to" do
    ann = user!("ann")
    signed_in = Wx.Push.api_token_id(:crypto.hash(:sha256, Accounts.issue_token(ann)))
    hex = String.duplicate("0aF9", 16)
    device = %{"token" => hex, "platform" => "ios", "environment" => "production", "bundle_id" => "app.wxlist"}

    for token <- ["../../3/device/" <> hex, hex <> "?x=1", hex <> "\n", String.duplicate("z", 64)] do
      assert {:error, :invalid} = Wx.Push.register(ann, signed_in, %{device | "token" => token})
    end

    assert {:error, :invalid} = Wx.Push.register(ann, signed_in, %{device | "bundle_id" => "app.wxlist.\r\nx: y"})
    assert :ok = Wx.Push.register(ann, signed_in, device)
    # The same device, however its hex is written.
    assert [%{token: kept}] = Wx.Push.devices(ann.id)
    assert kept == String.downcase(hex)
  end

  test "a request names at most #{Router.max_ids()} ids (the apps ask for 100 at a time)" do
    ann = user!("ann")
    list = list!(ann)
    ids = [list.id | for(_ <- 2..Router.max_ids(), do: UUIDv7.generate())]
    assert {:ok, %{objects: [_]}} = Router.call("GET", "lists", %{"ids" => ids}, ann)
    assert {:ok, %{objects: [_]}} = Router.call("GET", "lists", %{"ids" => Enum.join(ids, ",")}, ann)

    for path <- ~w(lists tasks users notes list_memberships), many = [UUIDv7.generate() | ids], ids <- [many, Enum.join(many, ",")] do
      assert {:error, 422, %{message: "Ask for at most" <> _}} = Router.call("GET", path, %{"ids" => ids}, ann)
    end
  end

  test "mail-in counts as new to-dos (rate-limited)" do
    ann = user!("ann")
    Wx.Rates.put_client_ip({10, 9, 8, 7})
    with_rates(%{task: %{person: %{seconds: 3600, max: 1}}}, fn ->
      assert {:ok, _} = Wx.MailIn.add(ann, %{subject: "One", text: ""})
      assert {:error, 429, _} = Wx.MailIn.add(ann, %{subject: "Two", text: ""})
    end)
  end

  test "a calendar title can't start a line of its own (a bare CR, other control characters)" do
    assert Wx.Calendar.escape("a\rDTSTART:1\nb\r\nc\u0000d\u001be") == "a\\nDTSTART:1\\nb\\nc" <> "de"
  end

  describe "smaller points" do
    test "the session cookie is Secure on https, and browsers are told to stay on it" do
      assert WxWeb.Endpoint.session_options(true)[:secure]
      refute WxWeb.Endpoint.session_options(false)[:secure]
      assert ["max-age=" <> _] = Plug.Test.conn(:get, "/") |> WxWeb.Endpoint.strict_transport(true) |> Plug.Conn.get_resp_header("strict-transport-security")
      assert [] = Plug.Test.conn(:get, "/") |> WxWeb.Endpoint.strict_transport(false) |> Plug.Conn.get_resp_header("strict-transport-security")
    end

    test "names, private folder titles and position keys have a length" do
      ann = user!("ann")
      long = String.duplicate("n", 256)
      assert {:error, 422, _} = Router.call("PUT", "users/#{ann.id}", %{"revision" => reload(ann).revision, "name" => long}, ann)
      assert {:error, 422, _} = Router.call("POST", "agents", %{"name" => long}, ann)
      assert {:error, 422, _} = Router.call("POST", "private_folders", %{"id" => UUIDv7.generate(), "title" => long, "sidebar_position" => "a0"}, ann)
      list = list!(ann)
      key = "a0" <> String.duplicate("V", 2_100)
      assert {:error, 422, _} = Router.call("POST", "tasks", %{"id" => UUIDv7.generate(), "list_id" => list.id, "title" => "x", "position" => key}, ann)
      assert {:ok, _} = Router.call("POST", "tasks", %{"id" => UUIDv7.generate(), "list_id" => list.id, "title" => "x", "position" => "a0" <> String.duplicate("V", 100)}, ann)
    end
  end
end
