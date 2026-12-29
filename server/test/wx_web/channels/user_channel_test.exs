defmodule WxWeb.UserChannelTest do
  # Not async: request tasks run outside the test process, so the sandbox is shared.
  use WxWeb.ChannelCase, async: false

  alias Wx.UUIDv7

  setup do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Groceries")
    share!(ann, list, bob)
    {:ok, ann: ann, bob: bob, list: reload(list)}
  end

  defp join!(user) do
    token = Wx.Accounts.issue_token(user)
    {:ok, socket} = connect(WxWeb.UserSocket, %{"token" => token})
    {:ok, _, socket} = subscribe_and_join(socket, "user:#{user.id}", %{})
    socket
  end

  defp request(socket, method, path, params \\ %{}) do
    push(socket, "request", %{"method" => method, "path" => path, "params" => params})
  end

  test "a request whose params aren't an object is answered, not an error of ours", %{ann: ann} do
    socket = join!(ann)

    for params <- [[], "x", 1] do
      ref = request(socket, "GET", "/devices", params)
      assert_reply ref, :error, %{status: 400}
    end
  end

  test "an app's devices say which one is asking", %{ann: ann} do
    Wx.Accounts.issue_token(ann, "iPhone")
    {:ok, socket} = connect(WxWeb.UserSocket, %{"token" => Wx.Accounts.issue_token(ann, "Mac")})
    {:ok, _, socket} = subscribe_and_join(socket, "user:#{ann.id}", %{})
    ref = request(socket, "GET", "/devices")
    assert_reply ref, :ok, %{devices: devices}
    assert devices |> Enum.map(&{&1.name, &1.current}) |> Enum.sort() == [{"Mac", true}, {"iPhone", false}]
  end

  test "connecting needs a valid token" do
    assert :error = connect(WxWeb.UserSocket, %{"token" => "nope"})
    assert :error = connect(WxWeb.UserSocket, %{})
  end

  test "you can only join your own topic", %{ann: ann, bob: bob} do
    {:ok, socket} = connect(WxWeb.UserSocket, %{"token" => Wx.Accounts.issue_token(ann)})
    assert {:error, %{reason: "unauthorized"}} = subscribe_and_join(socket, "user:#{bob.id}", %{})
  end

  test "many concurrent requests each get their own reply", %{ann: ann, list: list} do
    socket = join!(ann)

    refs =
      for i <- 1..50 do
        if rem(i, 2) == 0,
          do: {:root, request(socket, "GET", "/root")},
          else: {:revisions, request(socket, "GET", "/tasks/revisions", %{"list_id" => list.id})}
      end

    for {kind, ref} <- refs do
      case kind do
        :root -> assert_reply ref, :ok, %{object: %{type: "root"}}, 2_000
        :revisions -> assert_reply ref, :ok, %{revisions: []}, 2_000
      end
    end
  end

  test "errors come back as error replies with a status", %{ann: ann, list: list} do
    socket = join!(ann)

    ref = request(socket, "PUT", "/lists/#{list.id}", %{"revision" => 0, "title" => "x"})
    assert_reply ref, :error, %{status: 409, body: %{error: "conflict", current: %{id: _}}}

    ref = request(socket, "GET", "/nowhere")
    assert_reply ref, :error, %{status: 404}
  end

  test "an agent is online while it's connected, and last seen when it leaves", %{ann: ann} do
    {:ok, %{agent: agent}} = Wx.Agents.create(ann, "Claude")
    token = Wx.Accounts.issue_token(agent, "wx on Ann's Mac")
    seen = fn -> Wx.Agents.json(Wx.Repo.reload!(agent)) end
    {:ok, connection} = connect(WxWeb.UserSocket, %{"token" => token})
    {:ok, _, socket} = subscribe_and_join(connection, "user:#{agent.id}", %{})
    connected = seen.()
    assert connected.online

    Process.unlink(socket.channel_pid)
    ref = leave(socket)
    assert_reply ref, :ok
    ref = Process.monitor(socket.channel_pid)
    assert_receive {:DOWN, ^ref, _, _, _}
    left = seen.()
    refute left.online
    assert DateTime.compare(left.last_seen_at, connected.last_seen_at) == :gt
  end

  test "writes push the full object to every member, and only to members", %{ann: ann, bob: bob, list: list} do
    cat = user!("cat")
    socket = join!(ann)
    _bob_socket = join!(bob)
    _cat_socket = join!(cat)
    id = UUIDv7.generate()

    ref = request(socket, "POST", "/tasks", %{"id" => id, "list_id" => list.id, "title" => "Oat milk"})
    assert_reply ref, :ok, %{object: %{id: ^id, revision: 1}}

    # Both ann's and bob's channels push the change (two pushes in this test process).
    assert_push "change", %{objects: [%{type: "task", id: ^id, title: "Oat milk"}]}
    assert_push "change", %{objects: [%{type: "task", id: ^id}]}
    refute_push "change", _, 100
  end

  test "a user who loses access gets a gone marker instead of the object", %{ann: ann, bob: bob, list: list} do
    private = list!(ann, "Private")
    task = task!(ann, list, "Secret")
    socket = join!(ann)
    _bob_socket = join!(bob)

    ref = request(socket, "PUT", "/tasks/#{task.id}", %{"revision" => task.revision, "list_id" => private.id})
    assert_reply ref, :ok, _

    pushes =
      for _ <- 1..2 do
        assert_push "change", %{objects: [object]}
        object
      end

    assert Enum.any?(pushes, &match?(%{gone: true, id: _}, &1))
    assert Enum.any?(pushes, &match?(%{title: "Secret"}, &1))
  end

  describe "push" do
    test "older apps say how they're used: answered, and ignored", %{ann: ann} do
      socket = join!(ann)

      for state <- ["active", "present", "away"] do
        ref = push(socket, "in_use", %{"state" => state})
        assert_reply ref, :ok
      end
    end

    test "a self-hosted server says it was restored from a backup; ours never does", %{ann: ann} do
      joined = fn ->
        {:ok, socket} = connect(WxWeb.UserSocket, %{"token" => Wx.Accounts.issue_token(ann)})
        {:ok, reply, _} = subscribe_and_join(socket, "user:#{ann.id}", %{})
        reply
      end

      on_exit(fn -> for key <- [:restored, :self_hosted], do: Application.delete_env(:wxnderlist, key) end)
      Application.put_env(:wxnderlist, :restored, "a1")
      assert joined.() == %{push: false}
      Application.put_env(:wxnderlist, :self_hosted, true)
      assert joined.() == %{push: false, restored: "a1"}
      Application.put_env(:wxnderlist, :restored, nil)
      assert joined.() == %{push: false}
    end

    test "the join says when lists have a chat", %{ann: ann} do
      on_exit(fn -> Application.delete_env(:wxnderlist, :list_chat) end)
      Application.put_env(:wxnderlist, :list_chat, true)
      {:ok, socket} = connect(WxWeb.UserSocket, %{"token" => Wx.Accounts.issue_token(ann)})
      assert {:ok, %{push: false, list_chat: true}, _} = subscribe_and_join(socket, "user:#{ann.id}", %{})
    end

    test "registering this sign-in's device, and the join saying whether the server pushes", %{ann: ann} do
      token = Wx.Accounts.issue_token(ann)
      {:ok, socket} = connect(WxWeb.UserSocket, %{"token" => token})
      {:ok, %{push: false}, socket} = subscribe_and_join(socket, "user:#{ann.id}", %{})
      device = %{"token" => String.duplicate("e", 64), "platform" => "ios", "environment" => "sandbox", "bundle_id" => "app.wxlist"}

      # No APNs here: nothing kept.
      ref = push(socket, "push_device", device)
      assert_reply ref, :ok, %{push: false}
      assert Wx.Push.devices(ann.id) == []

      Wx.Push.Fake.on()
      on_exit(&Wx.Push.Fake.off/0)
      {:ok, socket} = connect(WxWeb.UserSocket, %{"token" => token})
      {:ok, %{push: true}, socket} = subscribe_and_join(socket, "user:#{ann.id}", %{})
      ref = push(socket, "push_device", device)
      assert_reply ref, :ok, %{push: true}
      assert [%{token: "eeee" <> _, platform: "ios", environment: "sandbox"}] = Wx.Push.devices(ann.id)

      ref = push(socket, "push_device", %{device | "platform" => "android"})
      assert_reply ref, :error, %{status: 422}

      ref = push(socket, "push_device_remove", %{})
      assert_reply ref, :ok
      assert Wx.Push.devices(ann.id) == []
    end
  end
end
