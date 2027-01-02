defmodule Wx.PushTest do
  use Wx.DataCase, async: false

  use Oban.Testing, repo: Wx.Repo
  import Swoosh.TestAssertions
  import Wx.SelfHostedHelpers, only: [setting: 2]
  import Wx.SyncHelpers
  alias Wx.Api.Router
  alias Wx.{Push, PushDevice, Repo}

  setup do
    Push.Fake.on()
    on_exit(&Push.Fake.off/0)
    :ok
  end

  defp sign_in(user), do: Push.api_token_id(:crypto.hash(:sha256, Wx.Accounts.issue_token(user)))

  defp device!(user, token \\ Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)) do
    :ok = Push.register(user, sign_in(user), %{"token" => token, "platform" => "ios", "environment" => "sandbox", "bundle_id" => "app.wxlist"})
    token
  end

  defp run_jobs do
    for job <- all_enqueued(worker: Push.Job) do
      :ok = perform_job(Push.Job, job.args)
      Repo.delete!(job)
    end

    for job <- all_enqueued(worker: Wx.Notify.EmailJob) do
      :ok = perform_job(Wx.Notify.EmailJob, job.args)
      Repo.delete!(job)
    end
  end

  describe "devices" do
    test "one per sign-in, a token on one only, invalid ones refused, people only" do
      ann = user!("ann")
      bob = user!("bob")
      signed_in = sign_in(ann)
      params = %{"token" => String.duplicate("a", 64), "platform" => "ios", "environment" => "production", "bundle_id" => "app.wxlist"}

      :ok = Push.register(ann, signed_in, params)
      # A new token from the same sign-in replaces the old.
      :ok = Push.register(ann, signed_in, %{params | "token" => String.duplicate("b", 64)})
      assert [%PushDevice{token: "bbbb" <> _}] = Push.devices(ann.id)

      # The phone is signed in as Bob now: the token moves.
      :ok = Push.register(bob, sign_in(bob), %{params | "token" => String.duplicate("b", 64)})
      assert Push.devices(ann.id) == []
      assert [_] = Push.devices(bob.id)

      assert {:error, :invalid} = Push.register(ann, signed_in, %{params | "platform" => "android"})
      assert {:error, :invalid} = Push.register(ann, signed_in, %{params | "environment" => "staging"})
      assert {:error, :invalid} = Push.register(ann, signed_in, Map.delete(params, "bundle_id"))
      assert {:error, :invalid} = Push.register(ann, signed_in, %{params | "token" => "short"})
      assert {:error, :not_a_person} = Push.register(%{ann | kind: "agent"}, signed_in, params)
    end

    test "signing out forgets the sign-in's device; at most #{Push.max_devices()} a person" do
      ann = user!("ann")
      token = Wx.Accounts.issue_token(ann)
      :ok = Push.register(ann, Push.api_token_id(:crypto.hash(:sha256, token)), %{"token" => String.duplicate("c", 64), "platform" => "macos", "environment" => "production", "bundle_id" => "app.wxlist"})
      assert [_] = Push.devices(ann.id)
      :ok = Wx.Accounts.revoke_token(token)
      assert Push.devices(ann.id) == []

      for _ <- 1..(Push.max_devices() + 3), do: device!(ann)
      assert length(Push.devices(ann.id)) == Push.max_devices()
    end
  end

  describe "deciding" do
    test "with devices: a push every time, and no email" do
      ann = user!("ann")
      bob = user!("bob")
      list = list!(ann, "Trip")
      share!(ann, list, bob)
      task = task!(bob, list, "Pack")
      device!(bob)

      {:ok, _} = Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "socks?"}, ann)
      run_jobs()
      assert_received {:push, %{token: _}, %{kind: "comment", title: "ann on Pack", body: "socks?", task_id: task_id, list_id: list_id}}
      assert task_id == task.id and list_id == list.id
      refute_email_sent()

      {:ok, _} = Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "and hats"}, ann)
      run_jobs()
      assert_received {:push, _, %{kind: "comment", body: "and hats"}}
      refute_email_sent()

      t = reload(task)
      {:ok, _} = Router.call("PUT", "tasks/#{t.id}", %{"revision" => t.revision, "assignee_id" => bob.id}, ann)
      run_jobs()
      assert_received {:push, _, %{kind: "assigned", title: "ann assigned you a to-do", body: "Pack", collapse: collapse}}
      assert collapse == task.id
    end

    test "a mention in a list's chat opens the list" do
      setting(:list_chat, true)
      ann = user!("ann")
      bob = user!("bob")
      list = list!(ann, "Trip")
      share!(ann, list, bob)
      device!(bob)

      {:ok, _} = Router.call("POST", "messages", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "text" => "**@bob** socks?"}, ann)
      run_jobs()
      assert_received {:push, _, %{kind: "chat_mentioned", title: "ann mentioned you in Trip", body: "@bob socks?", list_id: list_id, task_id: nil, collapse: list_id}}
      assert list_id == list.id
      refute_email_sent()
    end

    test "a push or email cut off more than a day ago (run again after a crash) isn't sent" do
      ann = user!("ann")
      bob = user!("bob")
      list = list!(ann, "Trip")
      share!(ann, list, bob)
      task = task!(bob, list, "Pack")
      device!(bob)
      {:ok, _} = Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "socks?"}, ann)
      [push] = all_enqueued(worker: Push.Job)
      long_ago = DateTime.add(DateTime.utc_now(), -2, :day)
      assert {:cancel, _} = perform_job(Push.Job, push.args, inserted_at: long_ago)
      refute_received {:push, _, _}
      for job <- all_enqueued(worker: Wx.Notify.EmailJob), do: assert({:cancel, _} = perform_job(Wx.Notify.EmailJob, job.args, inserted_at: long_ago))
      # An hour ago is fine.
      assert :ok = perform_job(Push.Job, push.args, inserted_at: DateTime.add(DateTime.utc_now(), -1, :hour))
      assert_received {:push, _, _}
    end

    test "finished jobs are deleted after a week, and cut-off ones run again" do
      # Tests run Oban without its plugins: this is what every other server starts with.
      conf = Oban.Config.new(Keyword.delete(Application.fetch_env!(:wxnderlist, Oban), :testing))
      assert {Oban.Pruner, [max_age: 604_800]} = List.keyfind(conf.plugins, Oban.Pruner, 0)
      assert {Oban.Lifeline, [rescue_after: 3_600_000]} = List.keyfind(conf.plugins, Oban.Lifeline, 0)
    end

    test "a comment deleted before the job runs: no push" do
      ann = user!("ann")
      bob = user!("bob")
      list = list!(ann, "Trip")
      share!(ann, list, bob)
      task = task!(bob, list, "Pack")
      device!(bob)

      {:ok, %{object: comment}} = Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "socks?"}, ann)
      assert [_] = all_enqueued(worker: Push.Job)
      {:ok, _} = Router.call("DELETE", "comments/#{comment.id}", %{"revision" => comment.revision}, ann)
      run_jobs()
      refute_received {:push, _, _}
    end

    test "a kind turned off isn't pushed; without devices or without APNs, email as before" do
      ann = user!("ann")
      {:ok, _} = Router.call("POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "notify_comments", "value" => "false"}, ann)
      assert :email = Push.deliver(ann.id, "notify_comments", %{kind: "comment"})
      device!(ann)
      assert :skip = Push.deliver(ann.id, "notify_comments", %{kind: "comment"})
      Push.Fake.off()
      assert :email = Push.deliver(ann.id, "notify_activity", %{kind: "assigned"})
    end

    test "invitations are emailed and pushed" do
      ann = user!("ann")
      bob = user!("bob")
      device!(bob)
      list = list!(ann, "Groceries")
      {:ok, _} = Router.call("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => bob.email, "role" => "editor"}, ann)
      run_jobs()
      assert_email_sent(subject: "ann invited you to “Groceries”")
      assert_received {:push, _, %{kind: "invited_list", title: "ann invited you to a list", body: "Groceries"}}
    end

    @tag :capture_log
    test "what APNs answers: gone for a device it doesn't know, its status otherwise" do
      key = :public_key.pem_encode([:public_key.pem_entry_encode(:PrivateKeyInfo, :public_key.generate_key({:namedCurve, :secp256r1}))])
      Application.put_env(:wxnderlist, :apns, key: key, key_id: "K", team_id: "T", topic: "app.wxlist", req_options: [plug: {Req.Test, __MODULE__}, connect_options: []])
      on_exit(fn -> Application.delete_env(:wxnderlist, :apns) end)
      device = %{token: "abcd", environment: "sandbox", bundle_id: "app.wxlist"}
      note = %{kind: "test", title: "t", body: "b", user_id: "u", thread: "x", collapse: "x"}

      for {status, reason, sent} <- [
            {400, "BadDeviceToken", :gone},
            {410, "Unregistered", :gone},
            {403, "InvalidProviderToken", {:error, {:apns, 403}}}
          ] do
        Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, status, Jason.encode!(%{reason: reason})))
        # Req warns about pool_timeout, which can't be given its new way together with connect_options.
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert Push.APNs.answer(device, note) == {:error, {status, reason}}
          assert Push.APNs.send(device, note) == sent
        end)
      end
    end

    test "a device APNs says is gone is forgotten" do
      ann = user!("ann")
      device!(ann, String.duplicate("dead", 16))
      keep = device!(ann)
      assert :push = Push.deliver(ann.id, "notify_activity", %{kind: "assigned", task_id: Wx.UUIDv7.generate()})
      # The to-do doesn't exist: nothing to say, nothing sent.
      run_jobs()
      refute_received {:push, _, _}

      :ok = Push.send_now(ann.id, %{kind: "assigned", title: "t", body: "b", user_id: ann.id, thread: "x", collapse: "x"})
      assert [%PushDevice{token: ^keep}] = Push.devices(ann.id)
    end
  end

  describe "a test notification (Wx.Release.send_test_push)" do
    defp said(email), do: ExUnit.CaptureIO.capture_io(fn -> :ok = Wx.Release.send_test_push(email) end)

    test "goes to each device, says Apple's reason for the ones refused, and forgets none" do
      ann = user!("ann")
      device!(ann)
      device!(ann, String.duplicate("dead", 16))
      device!(ann, String.duplicate("bad0", 16))

      output = said(ann.email)
      assert output =~ "1 of 3 devices got it. Apple refused the others:"
      assert output =~ "sandbox or production"
      assert output =~ "BadDeviceToken"
      assert output =~ "APNS_KEY_ID"
      assert output =~ "InvalidProviderToken"
      assert_received {:push, _, %{title: "Wxnderlist", body: "Notifications work."}}
      assert length(Push.devices(ann.id)) == 3
    end

    test "says how many when every device got it" do
      ann = user!("ann")
      device!(ann)
      assert said(ann.email) == "Sent to 1 device.\n"
    end

    test "says when there's nobody, no device, or no key" do
      ann = user!("ann")
      assert said("nobody@example.com") =~ "Nobody on this server"
      assert said(ann.email) =~ "has no devices"
      Push.Fake.off()
      assert said(ann.email) =~ "Push isn't set up"
    end
  end

  describe "APNs" do
    test "the payload has the alert, the to-do to open and no badge; the topic is the device's own app" do
      payload = Push.APNs.payload(%{kind: "comment", title: "ann on Pack", body: "socks?", task_id: "t1", list_id: "l1", user_id: "u1", thread: "l1", collapse: "t1"})
      assert payload.aps == %{alert: %{title: "ann on Pack", body: "socks?"}, sound: "default", "thread-id": "l1"}
      assert payload.task_id == "t1" and payload.list_id == "l1"
      refute Map.has_key?(payload.aps, :badge)
      refute Map.has_key?(Push.APNs.payload(%{kind: "invited_folder", title: "t", body: "b", user_id: "u", thread: "x", collapse: "c", task_id: nil}), :task_id)

      Application.put_env(:wxnderlist, :apns, topic: "app.wxlist")
      on_exit(fn -> Application.delete_env(:wxnderlist, :apns) end)
      assert Push.APNs.topic("app.wxlist") == "app.wxlist"
      assert Push.APNs.topic("app.wxlist.dev") == "app.wxlist.dev"
      assert Push.APNs.topic("com.someone.else") == "app.wxlist"
      assert Push.APNs.topic(nil) == "app.wxlist"
    end

    test "the provider token is an ES256 JWT the key's public half verifies" do
      {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
      jwt = Push.JWT.sign(%{alg: "ES256", kid: "KEY"}, %{iss: "TEAM", iat: 1}, private)
      assert {:ok, %{"iss" => "TEAM", "iat" => 1}} = Push.JWT.verify(jwt, public)
      assert :error = Push.JWT.verify(jwt <> "x", public)
    end
  end
end
