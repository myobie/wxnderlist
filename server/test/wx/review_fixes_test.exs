defmodule Wx.ReviewFixesTest do
  @moduledoc "Edge cases that once went wrong, kept right."
  # Not async: logger level, environment and application settings are shared.
  use Wx.DataCase, async: false

  import ExUnit.CaptureLog
  import Wx.SyncHelpers
  alias Wx.{Folders, Lists, UUIDv7}

  describe "the request log" do
    setup do
      level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: level) end)
    end

    defp request(method, path) do
      capture_log(fn -> Plug.Test.conn(method, path) |> WxWeb.Endpoint.call([]) end)
    end

    test "never holds an address with a secret in it" do
      for {method, path} <- [
            {:get, "/sign_in/s3cr3tlink"},
            {:get, "/join/s3cr3tlink"},
            {:get, "/calendar/s3cr3tlink.ics"},
            {:post, "/mcp/s3cr3tlink"},
            {:get, "/mcp/s3cr3tlink"},
            {:post, "/mail/s3cr3tlink"}
          ] do
        refute request(method, path) =~ "s3cr3tlink", "#{method} #{path} was logged"
      end
    end

    test "still holds other addresses" do
      assert request(:get, "/sign_in") =~ "GET /sign_in"
    end

    test "hides secrets in logged parameters" do
      filtered = Phoenix.Logger.filter_values(%{"secret" => "a", "code" => "b", "token" => "c", "title" => "Milk"}, Application.get_env(:phoenix, :filter_parameters))
      assert filtered == %{"secret" => "[FILTERED]", "code" => "[FILTERED]", "token" => "[FILTERED]", "title" => "Milk"}
    end
  end

  describe "email settings" do
    @needed %{
      "DATABASE_URL" => "ecto://u:p@localhost/d", "SECRET_KEY_BASE" => String.duplicate("x", 64), "PHX_HOST" => "wx.test",
      "STORAGE_BUCKET" => "b", "STORAGE_ACCESS_KEY_ID" => "k", "STORAGE_SECRET_ACCESS_KEY" => "s", "STORAGE_HOST" => "h"
    }

    defp mailer(env) do
      env = Map.merge(Map.merge(@needed, %{"POSTMARK_API_KEY" => nil, "CLOUDFLARE_EMAIL_TOKEN" => nil, "CLOUDFLARE_ACCOUNT_ID" => nil}), env)
      before = Map.new(env, fn {k, _} -> {k, System.get_env(k)} end)
      System.put_env(env)

      try do
        Config.Reader.read!("config/runtime.exs", env: :prod, target: :host)[:wxnderlist][Wx.Mailer][:adapter]
      after
        System.put_env(before)
      end
    end

    test "a blank key is no key: mail goes to the log" do
      assert mailer(%{}) == Swoosh.Adapters.Logger
      assert mailer(%{"POSTMARK_API_KEY" => ""}) == Swoosh.Adapters.Logger
      assert mailer(%{"CLOUDFLARE_EMAIL_TOKEN" => " "}) == Swoosh.Adapters.Logger
    end

    test "a key is used" do
      assert mailer(%{"POSTMARK_API_KEY" => "k"}) == Swoosh.Adapters.Postmark
      assert mailer(%{"CLOUDFLARE_EMAIL_TOKEN" => "t", "CLOUDFLARE_ACCOUNT_ID" => "a"}) == Wx.Mailer.Cloudflare
    end
  end

  describe "sending a create again" do
    test "a list: not once you've been removed from it" do
      ann = user!("ann")
      bob = user!("bob")
      list = list!(ann, "Trip")
      share!(ann, list, bob)
      params = %{"id" => list.id, "title" => "Trip"}
      assert {:ok, %{value: %{id: id}}} = Lists.create(ann, params)
      assert id == list.id

      # However it happened, she isn't in it any more (Bob is).
      anns = membership!(ann, list)
      Repo.update_all(where(Wx.ListMembership, id: ^anns.id), set: [deleted_at: DateTime.utc_now()])
      assert {:error, :not_found} = Lists.create(ann, params)
    end

    test "a shared folder: not once it's deleted" do
      ann = user!("ann")
      params = %{"id" => UUIDv7.generate(), "title" => "Home"}
      {:ok, _} = Folders.create_shared(ann, params)
      assert {:ok, %{value: folder}} = Folders.create_shared(ann, params)
      {:ok, _} = Folders.delete_shared(ann, folder.id, %{"revision" => reload(folder).revision})
      assert {:error, :not_found} = Folders.create_shared(ann, params)
    end
  end

  describe "link previews" do
    # A tiny web server; sends what it was asked back to the test.
    setup do
      test = self()
      {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}, reuseaddr: true])
      {:ok, port} = :inet.port(socket)

      pid =
        spawn_link(fn ->
          case :gen_tcp.accept(socket) do
            {:ok, client} ->
              {:ok, asked} = :gen_tcp.recv(client, 0, 2_000)
              send(test, {:asked, asked})
              # An icon named: no second request for /favicon.ico (this server answers once; it would wait 8 s).
              body = ~s(<title>Found it</title><link rel="icon" href="/icon.png">)
              :gen_tcp.send(client, "HTTP/1.1 200 OK\r\ncontent-length: #{byte_size(body)}\r\n\r\n#{body}")
              :gen_tcp.close(client)

            _ ->
              :ok
          end
        end)

      on_exit(fn ->
        Process.exit(pid, :kill)
        Application.delete_env(:wxnderlist, :link_preview_resolver)
        Application.delete_env(:wxnderlist, :link_preview_private_ok)
      end)

      {:ok, port: port}
    end

    test "connect to the address that was checked, without looking the name up again", %{port: port} do
      Application.put_env(:wxnderlist, :link_preview_private_ok, true)
      # Only our lookup knows this name: anything that looked it up again would fail.
      Application.put_env(:wxnderlist, :link_preview_resolver, fn "rebind.invalid" -> {:ok, [{127, 0, 0, 1}]} end)
      assert %{title: "Found it"} = Wx.LinkPreview.fetch("http://rebind.invalid:#{port}/page?q=1")
      assert_receive {:asked, asked}
      assert asked =~ "GET /page?q=1 "
      assert String.downcase(asked) =~ "host: rebind.invalid"
    end

    test "never a private address, even beside a public one", %{port: port} do
      for addresses <- [[{127, 0, 0, 1}], [{127, 0, 0, 1}, {93, 184, 216, 34}], [{10, 0, 0, 1}], [{224, 0, 0, 1}], [{169, 254, 169, 254}], [{0, 0, 0, 0, 0, 0, 0, 1}]] do
        Application.put_env(:wxnderlist, :link_preview_resolver, fn _ -> {:ok, addresses} end)
        assert %{title: nil} = Wx.LinkPreview.fetch("http://rebind.invalid:#{port}/")
      end

      refute_receive {:asked, _}, 50
    end
  end

  test "a connection with too many requests waiting is told to try later (503, which the apps retry)" do
    socket = %Phoenix.Socket{assigns: %{user: user!("ann"), in_flight: 32, queue: :queue.from_list(Enum.to_list(1..1_000))}}
    assert {:reply, {:error, %{status: 503}}, ^socket} = WxWeb.UserChannel.handle_in("request", %{}, socket)
  end
end
