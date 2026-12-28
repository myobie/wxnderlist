defmodule WxWeb.MCPOAuthTest do
  use WxWeb.ConnCase, async: false
  import Wx.SyncHelpers
  import Ecto.Query, only: [from: 2]
  require Phoenix.LiveViewTest
  alias Wx.MCP.{OAuth, Client}

  setup do
    user = user!("Noel")
    session = Wx.Accounts.issue_token(user, "Browser")
    uri = "https://client.example/callback?test=1"

    reg =
      build_conn()
      |> post("/oauth/register", %{client_name: "Claude", redirect_uris: [uri]})
      |> json_response(201)

    verifier = Client.random()

    p = %{
      "client_id" => reg["client_id"],
      "redirect_uri" => uri,
      "state" => "abc &?",
      "response_type" => "code",
      "scope" => "wx:read wx:write wx:share offline_access",
      "resource" => OAuth.resource(),
      "code_challenge_method" => "S256",
      "code_challenge" => Base.url_encode64(Client.hash(verifier), padding: false)
    }

    %{user: user, session: session, p: p, verifier: verifier}
  end

  defp consent(c, opts) do
    conn = build_conn() |> init_test_session(token: c.session) |> get("/oauth/authorize", c.p)
    html = html_response(conn, 200)
    assert html =~ "As me"
    assert html =~ "As an agent"
    [_, ticket] = Regex.run(~r/name="ticket" value="([^"]+)"/, html)

    conn =
      conn
      |> recycle()
      |> post(
        "/oauth/consent",
        Map.merge(%{"decision" => "allow", "ticket" => ticket, "mode" => "self"}, opts)
      )

    query = conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    assert query["state"] == c.p["state"] and query["iss"] == OAuth.issuer() and
             query["test"] == "1"

    query
  end

  defp request(c, opts) do
    %{"code" => code} = consent(c, opts)

    %{
      "grant_type" => "authorization_code",
      "code" => code,
      "code_verifier" => c.verifier,
      "client_id" => c.p["client_id"],
      "resource" => OAuth.resource(),
      "redirect_uri" => c.p["redirect_uri"]
    }
  end

  defp tokens(p), do: build_conn() |> post("/oauth/token", p) |> json_response(200)

  defp tool(name, args),
    do: %{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: args}}

  defp rpc(t, msg) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> t["access_token"])
    |> put_req_header("content-type", "application/json")
    |> post("/mcp", Jason.encode!(msg))
  end

  test "discovery, sign-in resume, denial and strict redirect validation", c do
    conn = post(build_conn(), "/mcp", %{})
    assert conn.status == 401
    assert [OAuth.challenge()] == get_resp_header(conn, "www-authenticate")

    for path <- [
          "/.well-known/oauth-protected-resource",
          "/.well-known/oauth-protected-resource/mcp"
        ] do
      assert json_response(get(build_conn(), path), 200)["resource"] == OAuth.resource()
    end

    assert json_response(get(build_conn(), "/.well-known/oauth-authorization-server"), 200)[
             "code_challenge_methods_supported"
           ] == ["S256"]

    assert get(build_conn(), "/oauth/authorize", %{
             c.p
             | "redirect_uri" => "https://wrong.example"
           })
           |> json_response(400)

    conn = get(build_conn(), "/oauth/authorize", c.p)
    assert redirected_to(conn) == "/sign_in"
    conn = conn |> recycle() |> init_test_session(token: c.session) |> get("/oauth/resume")
    assert html_response(conn, 200) =~ "client.example"
    assert consent(c, %{"decision" => "cancel"})["error"] == "access_denied"
    assert OAuth.connections(c.user) == []
  end

  test "an app that asks only for the challenge's scopes still gets a refresh token, and it works", c do
    c = %{c | p: %{c.p | "scope" => "wx:read wx:write wx:share"}}
    t = tokens(request(c, %{"wx:write" => "yes"}))
    assert t["scope"] == "wx:read wx:write offline_access"
    assert is_binary(t["refresh_token"])

    refreshed = tokens(%{client_id: c.p["client_id"], grant_type: "refresh_token", refresh_token: t["refresh_token"]})
    assert refreshed["access_token"] != t["access_token"] and is_binary(refreshed["refresh_token"])
    assert rpc(refreshed, tool("lists", %{})).status == 200
  end

  test "one use PKCE, no scope escalation, refresh rotation and family revocation", c do
    p = request(c, %{})

    for k <- ~w(code_verifier resource redirect_uri client_id) do
      assert post(build_conn(), "/oauth/token", Map.put(p, k, Client.random()))
             |> json_response(400)
    end

    t = tokens(p)
    assert post(build_conn(), "/oauth/token", p) |> json_response(400)
    assert t["scope"] == "wx:read offline_access"
    assert rpc(t, tool("lists", %{})).status == 200
    assert rpc(t, tool("add_task", %{title: "no", list: "Inbox"})).status == 403

    assert rpc(t, %{
             jsonrpc: "2.0",
             id: 1,
             method: "resources/read",
             params: %{uri: "ui://wxnderlist/app.html"}
           }).resp_body =~ "data-read-only"

    r = %{
      client_id: c.p["client_id"],
      grant_type: "refresh_token",
      refresh_token: t["refresh_token"]
    }

    t2 = tokens(r)
    refute t2["refresh_token"] == t["refresh_token"]
    assert rpc(t2, tool("lists", %{})).status == 200
    used_ago(t["refresh_token"], 61)
    assert post(build_conn(), "/oauth/token", r) |> json_response(400) == %{"error" => "invalid_grant"}
    assert rpc(t2, tool("lists", %{})).status == 401
  end

  defp used_ago(token, seconds) do
    Wx.Repo.get!(Wx.MCP.RefreshToken, Client.hash(token))
    |> Ecto.Changeset.change(used_at: DateTime.add(DateTime.utc_now(), -seconds))
    |> Wx.Repo.update!()
  end

  test "a refresh sent again because its answer got lost works, and so do both answers' tokens", c do
    t = tokens(request(c, %{}))
    refresh = &%{client_id: c.p["client_id"], grant_type: "refresh_token", refresh_token: &1}
    lost = tokens(refresh.(t["refresh_token"]))
    again = tokens(refresh.(t["refresh_token"]))
    assert rpc(again, tool("lists", %{})).status == 200
    # The retry doesn't extend the time: it counts from the first use.
    used_ago(t["refresh_token"], 59)
    assert tokens(refresh.(t["refresh_token"]))
    # Whoever got the first answer carries on with it.
    assert rpc(tokens(refresh.(lost["refresh_token"])), tool("lists", %{})).status == 200
    assert [_] = OAuth.connections(c.user)
  end

  test "every answer to one refresh token is the same tokens, so a copied one can't start a line of its own", c do
    t = tokens(request(c, %{}))
    refresh = &%{client_id: c.p["client_id"], grant_type: "refresh_token", refresh_token: &1}
    first = tokens(refresh.(t["refresh_token"]))
    copied = tokens(refresh.(t["refresh_token"]))
    assert Map.take(copied, ~w(access_token refresh_token scope)) == Map.take(first, ~w(access_token refresh_token scope))
    # The retry doesn't end the first answer's access, nor make it last longer.
    assert rpc(first, tool("lists", %{})).status == 200
    assert copied["expires_in"] in 3500..3600

    # One of the two carries on; the other is a replay once the minute is over, and ends the connection.
    next = tokens(refresh.(first["refresh_token"]))
    assert rpc(next, tool("lists", %{})).status == 200
    used_ago(copied["refresh_token"], 61)
    assert post(build_conn(), "/oauth/token", refresh.(copied["refresh_token"])) |> json_response(400) == %{"error" => "invalid_grant"}
    assert rpc(next, tool("lists", %{})).status == 401
    assert OAuth.connections(c.user) == []
  end

  test "Claude, which asks for the challenge's scopes, gets offered Sharing, unticked", c do
    conn = post(build_conn(), "/mcp", %{})
    [challenge] = get_resp_header(conn, "www-authenticate")
    [_, scope] = Regex.run(~r/scope="([^"]+)"/, challenge)
    p = %{c.p | "scope" => scope <> " offline_access"}
    html = build_conn() |> init_test_session(token: c.session) |> get("/oauth/authorize", p) |> html_response(200)
    [share] = Regex.run(~r/<input[^>]+name="wx:share"[^>]*>/, html)
    refute share =~ "disabled"
    refute share =~ "checked"
    refute html =~ "hasn’t requested Sharing"
  end

  test "clients are told to register, not to send a document this server may not be able to fetch", _c do
    path = "/.well-known/oauth-authorization-server"
    meta = json_response(get(build_conn(), path), 200)
    refute meta["client_id_metadata_document_supported"]
    assert meta["registration_endpoint"] == OAuth.issuer() <> "/oauth/register"

    Application.put_env(:wxnderlist, :mcp_client_documents, true)
    on_exit(fn -> Application.delete_env(:wxnderlist, :mcp_client_documents) end)
    assert json_response(get(build_conn(), path), 200)["client_id_metadata_document_supported"]
  end

  test "a client's document is only looked at when this server says it takes them", c do
    id = "https://client.example/oauth/client.json"
    # One fetched before, so this test needs no network.
    Wx.Repo.insert!(%Client{id: id, name: "Docs", redirects: [c.p["redirect_uri"]], method: "none", used_at: DateTime.utc_now(), expires_at: DateTime.add(DateTime.utc_now(), 3600)})
    p = %{c.p | "client_id" => id}
    assert OAuth.authorize(p) == :error

    Application.put_env(:wxnderlist, :mcp_client_documents, true)
    on_exit(fn -> Application.delete_env(:wxnderlist, :mcp_client_documents) end)
    assert {:ok, %{client_name: "Docs"}} = OAuth.authorize(p)
  end

  test "a code exchange may leave out the resource the code is bound to, but not name another", c do
    p = request(c, %{})
    assert post(build_conn(), "/oauth/token", %{p | "resource" => "https://other.example/mcp"}) |> json_response(400)
    assert tokens(Map.delete(p, "resource"))["access_token"]
  end

  test "unused clients and old refresh tokens are deleted, whether or not sweeping is on", c do
    t = tokens(request(c, %{}))
    old = DateTime.add(DateTime.utc_now(), -91, :day)
    {:ok, %{client_id: idle}} = Client.register(%{"redirect_uris" => ["https://idle.example/cb"]})
    {:ok, %{client_id: recent}} = Client.register(%{"redirect_uris" => ["https://recent.example/cb"]})
    Wx.Repo.update_all(from(x in Client, where: x.id in ^[idle, c.p["client_id"]]), set: [used_at: old])
    tokens(%{client_id: c.p["client_id"], grant_type: "refresh_token", refresh_token: t["refresh_token"]})
    used = Client.hash(t["refresh_token"])
    Wx.Repo.update_all(from(r in Wx.MCP.RefreshToken, where: r.digest == ^used), set: [issued_at: old])

    refute Wx.DeletedAtSweeper.on?()
    assert :ok = Wx.DeletedAtSweeper.perform(%{})
    refute Wx.Repo.get(Client, idle)
    assert Wx.Repo.get(Client, recent)
    # Long registered, but connected.
    assert Wx.Repo.get(Client, c.p["client_id"])
    refute Wx.Repo.get(Wx.MCP.RefreshToken, used)
    assert [_] = OAuth.connections(c.user)
  end

  test "signing in keeps a client from being deleted", c do
    old = DateTime.add(DateTime.utc_now(), -91, :day)
    Wx.Repo.update_all(from(x in Client, where: x.id == ^c.p["client_id"]), set: [used_at: old])
    assert {:ok, _} = OAuth.authorize(c.p)
    Client.prune(DateTime.utc_now())
    assert Wx.Repo.get(Client, c.p["client_id"])
  end

  test "an app that registered and never connected is deleted after a week", c do
    days = fn n -> DateTime.add(DateTime.utc_now(), -n, :day) end
    register = fn -> elem(Client.register(%{"redirect_uris" => ["https://never.example/cb"]}), 1).client_id end
    {week, new} = {register.(), register.()}
    tokens(request(c, %{}))
    Wx.Repo.delete_all(Wx.MCP.RefreshToken)
    Wx.Repo.delete_all(Wx.MCP.Grant)
    Wx.Repo.update_all(from(x in Client, where: x.id == ^week), set: [used_at: days.(8)])
    Wx.Repo.update_all(from(x in Client, where: x.id == ^new), set: [used_at: days.(6)])
    Wx.Repo.update_all(from(x in Client, where: x.id == ^c.p["client_id"]), set: [used_at: days.(80)])
    Client.prune(DateTime.utc_now())
    refute Wx.Repo.get(Client, week)
    assert Wx.Repo.get(Client, new)
    # It was connected once: 90 days, so it can connect again.
    assert Wx.Repo.get(Client, c.p["client_id"])
  end

  test "only so many apps nobody connected are kept, and a new one is never refused", c do
    limits = Application.get_env(:wxnderlist, :limits, %{})
    on_exit(fn -> Application.put_env(:wxnderlist, :limits, limits) end)
    Application.put_env(:wxnderlist, :limits, Map.put(limits, :assistants_not_connected, 3))
    tokens(request(c, %{}))
    # The connected one is the oldest of all, and doesn't count.
    Wx.Repo.update_all(from(x in Client, where: x.id == ^c.p["client_id"]), set: [used_at: DateTime.add(DateTime.utc_now(), -80, :day)])

    ids =
      for _ <- 1..5 do
        (build_conn() |> post("/oauth/register", %{client_name: "Claude", redirect_uris: ["https://many.example/cb"]}) |> json_response(201))["client_id"]
      end

    assert Enum.map(ids, &(Wx.Repo.get(Client, &1) != nil)) == [false, false, true, true, true]
    assert Wx.Repo.get(Client, c.p["client_id"])
  end

  test "a person connects only so many assistants an hour; others at the same address aren't held up", c do
    max = Wx.Rates.all().oauth_allow.person.max
    :ok = Wx.Rates.check(:oauth_allow, [person: c.user.id], amount: max - 1)
    tokens(request(c, %{}))

    allow = fn session ->
      conn = build_conn() |> init_test_session(token: session) |> get("/oauth/authorize", c.p)
      [_, ticket] = Regex.run(~r/name="ticket" value="([^"]+)"/, html_response(conn, 200))
      conn |> recycle() |> post("/oauth/consent", %{ticket: ticket, decision: "allow", mode: "self"})
    end

    assert html_response(allow.(c.session), 200) =~ "Try again in an hour"
    assert [_] = OAuth.connections(c.user)
    assert redirected_to(allow.(Wx.Accounts.issue_token(user!("Ben"), "Browser"))) =~ "code="
  end

  test "a person has only so many connections, and the page says what to do", c do
    limits = Application.get_env(:wxnderlist, :limits, %{})
    on_exit(fn -> Application.put_env(:wxnderlist, :limits, limits) end)
    Application.put_env(:wxnderlist, :limits, Map.put(limits, :connections_per_person, 1))
    tokens(request(c, %{}))
    conn = build_conn() |> init_test_session(token: c.session) |> get("/oauth/authorize", c.p)
    [_, ticket] = Regex.run(~r/name="ticket" value="([^"]+)"/, html_response(conn, 200))
    conn = conn |> recycle() |> post("/oauth/consent", %{ticket: ticket, decision: "allow", mode: "self"})
    assert html_response(conn, 200) =~ "too many connected apps"
    assert [_] = OAuth.connections(c.user)
  end

  test "self writes are attributed, a denied batch has no effects, device APIs reject OAuth", c do
    t = tokens(request(c, %{"wx:write" => "yes"}))
    add = tool("add_task", %{title: "Bread", list: "Inbox"})
    assert rpc(t, [add, tool("invite", %{})]).status == 403
    assert Wx.Web.tasks_in_list(c.user, inbox!(c.user).id) == []
    assert rpc(t, add).status == 200
    assert rpc(t, tool("activity", %{list: "Inbox"})).resp_body =~ "Noel via Claude"

    assert build_conn()
           |> put_req_header("authorization", "Bearer " <> t["access_token"])
           |> get("/api/agents")
           |> response(401)

    assert post(build_conn(), "/oauth/revoke", %{
             client_id: c.p["client_id"],
             token: t["access_token"]
           }).status == 200

    assert rpc(t, add).status == 401
  end

  test "members see client attribution separately from the person's direct edits", c do
    other = user!("Juno")
    list = list!(c.user, "Team")
    share!(c.user, list, other)
    task!(c.user, list, "Direct")
    token = tokens(request(c, %{"wx:write" => "yes"}))

    add = rpc(token, tool("add_task", %{title: "Through MCP", list: list.id}))
    task = get_in(json_response(add, 200), ["result", "structuredContent", "added", "id"])
    assert task
    assert rpc(token, tool("comment", %{task: task, text: "Hello"})).status == 200

    assert rpc(token, tool("update_task", %{task: task, assignee: other.id, completed: true})).status ==
             200

    events = Wx.Web.activity_feed(other).days |> Enum.flat_map(& &1.events)
    assert Enum.any?(events, &(&1.kind == :created and is_nil(&1.via)))

    for kind <- [:created, :commented, :assigned, :completed] do
      assert Enum.any?(
               events,
               &(&1.kind == kind and &1.via == "Claude" and &1.actor_id == c.user.id)
             )
    end
  end

  test "a new assignable agent gets folder access without another secret, existing identity survives disconnect",
       c do
    id = Wx.UUIDv7.generate()

    {:ok, _} =
      Wx.Web.api(c.user, "POST", "shared_folders", %{
        "id" => id,
        "membership_id" => Wx.UUIDv7.generate(),
        "title" => "Work"
      })

    opts = %{"mode" => "agent", "name" => "Claude", "agent" => "new", "folders" => [id]}
    t = tokens(request(c, opts))
    [agent] = Wx.Agents.list(c.user)
    assert agent.name == "Claude"
    assert Wx.McpUrls.list(agent) == []
    assert Enum.map(OAuth.folders(agent), & &1.id) == [id]
    assert rpc(t, tool("work_queue", %{})).resp_body =~ "waiting"
    refute rpc(t, tool("lists", %{})).resp_body =~ inbox!(c.user).id
    [app] = OAuth.connections(c.user)
    OAuth.disconnect(user!("other"), app.id)
    assert rpc(t, tool("lists", %{})).status == 200
    OAuth.disconnect(c.user, app.id)
    assert rpc(t, tool("lists", %{})).status == 401
    tokens(request(c, %{opts | "agent" => agent.id}))
    assert [agent.id] == Enum.map(Wx.Agents.list(c.user), & &1.id)
  end

  test "switching accounts resumes authorization but invalidates the first consent ticket", c do
    conn = build_conn() |> init_test_session(token: c.session) |> get("/oauth/authorize", c.p)
    [_, ticket] = Regex.run(~r/name="ticket" value="([^"]+)"/, html_response(conn, 200))
    switch = conn |> recycle() |> post("/oauth/consent", %{ticket: ticket, decision: "switch"})
    assert redirected_to(switch) == "/sign_in"
    refute Wx.Accounts.user_for_token(c.session)
    other = user!("Other")

    next =
      switch
      |> recycle()
      |> init_test_session(token: Wx.Accounts.issue_token(other, "Browser"))
      |> get("/oauth/resume")

    assert html_response(next, 200) =~ other.email

    assert next
           |> recycle()
           |> post("/oauth/consent", %{ticket: ticket, decision: "allow", mode: "self"})
           |> json_response(400)

    assert OAuth.connections(other) == []
  end

  test "sharing alone never authorizes a write and another person's agent cannot be chosen", c do
    t = tokens(request(c, %{"wx:share" => "yes"}))
    assert t["scope"] == "wx:read wx:share offline_access"

    for args <- [%{title: "New"}, %{title: "New", for: "Someone"}, %{title: "New", for: nil}] do
      conn = rpc(t, tool("create_list", args))
      assert json_response(conn, 403)["scope"] =~ "wx:write"
    end

    {:ok, other} = Wx.Agents.create_identity(user!("Other"), "Private agent", nil)
    {:ok, req} = OAuth.authorize(c.p)
    assert {:error, _} = OAuth.allow(c.user, req, %{"mode" => "agent", "agent" => other.id})

    assert {:error, _} =
             OAuth.allow(c.user, req, %{
               "mode" => "agent",
               "agent" => "new",
               "name" => "Bot",
               "folders" => [Wx.UUIDv7.generate()]
             })

    assert Wx.Agents.list(c.user) == []
  end

  test "expired connections are hidden and swept with their token families", c do
    t = tokens(request(c, %{}))
    [grant] = OAuth.connections(c.user)
    old = DateTime.add(DateTime.utc_now(), -100, :day)

    Wx.Repo.get!(Wx.MCP.Grant, grant.id)
    |> Ecto.Changeset.change(created_at: old, access_until: old)
    |> Wx.Repo.update!()

    assert rpc(t, tool("lists", %{})).status == 401
    assert OAuth.connections(c.user) == []
    tokens(request(c, %{}))
    assert {1, _} = OAuth.prune_expired()
    refute Wx.Repo.get(Wx.MCP.RefreshToken, Client.hash(t["refresh_token"]))
    assert [_] = OAuth.connections(c.user)
  end

  test "web client metadata negotiates public authentication only when supported" do
    chatgpt = %{
      "client_name" => "ChatGPT",
      "redirect_uris" => ["https://chatgpt.com/connector_platform_oauth_redirect"],
      "token_endpoint_auth_method" => "private_key_jwt",
      "token_endpoint_auth_methods_supported" => ["none", "private_key_jwt"]
    }

    assert {:ok, "ChatGPT", [_]} = Client.public_metadata(chatgpt)

    assert :error =
             Client.public_metadata(Map.delete(chatgpt, "token_endpoint_auth_methods_supported"))

    assert :error =
             Client.public_metadata(%{
               chatgpt
               | "token_endpoint_auth_methods_supported" => ["private_key_jwt"]
             })

    assert {:ok, "Claude", [_]} =
             Client.public_metadata(%{
               "client_name" => "Claude",
               "redirect_uris" => ["https://claude.ai/api/mcp/auth_callback"],
               "token_endpoint_auth_method" => "none"
             })
  end

  test "an invalid agent name preserves identity, folders and reduced permissions", c do
    folder = Wx.UUIDv7.generate()

    {:ok, _} =
      Wx.Web.api(c.user, "POST", "shared_folders", %{
        "id" => folder,
        "membership_id" => Wx.UUIDv7.generate(),
        "title" => "Work"
      })

    conn = build_conn() |> init_test_session(token: c.session) |> get("/oauth/authorize", c.p)
    [_, ticket] = Regex.run(~r/name="ticket" value="([^"]+)"/, html_response(conn, 200))

    form = %{
      "ticket" => ticket,
      "decision" => "allow",
      "mode" => "agent",
      "agent" => "new",
      "name" => "   ",
      "folders" => [folder],
      "wx:share" => "yes"
    }

    conn = conn |> recycle() |> post("/oauth/consent", form)
    html = html_response(conn, 200)
    assert html =~ "Give it a name"
    assert html =~ ~r/value="agent" checked/
    refute html =~ ~r/value="self" checked/
    refute html =~ ~r/name="wx:write"[^>]+checked/
    assert html =~ ~r/name="wx:share"[^>]+checked/
    assert html =~ ~r/name="folders\[\]"[^>]+checked/
    assert Wx.Agents.list(c.user) == []
    assert OAuth.connections(c.user) == []
  end

  test "abandoned sign-in makes no agent and existing access includes inherited folders and direct lists",
       c do
    folder = Wx.UUIDv7.generate()

    {:ok, _} =
      Wx.Web.api(c.user, "POST", "shared_folders", %{
        "id" => folder,
        "membership_id" => Wx.UUIDv7.generate(),
        "title" => "Team"
      })

    pending =
      request(c, %{
        "mode" => "agent",
        "agent" => "new",
        "name" => "Assistant",
        "folders" => [folder]
      })

    assert Wx.Agents.list(c.user) == []
    assert OAuth.connections(c.user) == []
    tokens(pending)
    [agent] = Wx.Agents.list(c.user)
    list = list!(c.user, "Trip")

    {:ok, _} =
      Wx.Web.api(c.user, "POST", "list_memberships", %{
        "id" => Wx.UUIDv7.generate(),
        "list_id" => list.id,
        "agent_id" => agent.id
      })

    # Signing in again as it (the app names it): its own screen, nothing new to make.
    conn = build_conn() |> init_test_session(token: c.session) |> get("/oauth/authorize", Map.put(c.p, "agent_hint", "assistant"))
    html = html_response(conn, 200)
    assert html =~ "Sign in as <bdi>Assistant</bdi>"
    assert html =~ "Nothing new is made"
    assert html =~ "in Team, Trip"
    refute html =~ ~s(name="name")
    refute html =~ "As an agent"
    assert [app] = OAuth.connections(c.user)
    assert html =~ app.id

    # And allowing it signs in as that agent: no name asked for, no new agent.
    [_, ticket] = Regex.run(~r/name="ticket" value="([^"]+)"/, html)
    [_, agent_field] = Regex.run(~r/name="agent" value="([^"]+)"/, html)
    conn = conn |> recycle() |> post("/oauth/consent", %{"ticket" => ticket, "decision" => "allow", "mode" => "agent", "agent" => agent_field, "wx:write" => "yes"})
    %{"code" => _} = conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert [agent.id] == Enum.map(Wx.Agents.list(c.user), & &1.id)
  end

  test "a name the app gives that isn't one of your agents is the new agent's name", c do
    {:ok, _} = Wx.Agents.create_identity(c.user, "Claude", nil)
    html = build_conn() |> init_test_session(token: c.session) |> get("/oauth/authorize", Map.put(c.p, "agent_hint", "Garden")) |> html_response(200)
    assert html =~ "Connect <bdi>Claude</bdi> to Wxnderlist"
    assert html =~ ~r/value="agent" checked/
    assert html =~ ~s(name="name" value="Garden")
    # Existing agents aren't offered: As an agent always makes a new one.
    refute html =~ ~s(<option)
    pending = request(Map.put(c, :p, Map.put(c.p, "agent_hint", "Garden")), %{"mode" => "agent", "name" => "Garden"})
    tokens(pending)
    assert ["Claude", "Garden"] == c.user |> Wx.Agents.list() |> Enum.map(& &1.name) |> Enum.sort()
  end

  test "acting as you, the name is what the connection is called in your settings", c do
    tokens(request(c, %{"mode" => "self", "name" => "Claude on my laptop"}))
    assert [%{name: "Claude on my laptop", mode: "self"}] = OAuth.connections(c.user)
  end

  test "replacement is explicit, actor and client bound, and takes effect only at exchange", c do
    t = tokens(request(c, %{}))
    [old] = OAuth.connections(c.user)
    second = tokens(request(c, %{}))
    replace = %{c.user.id => old.id}
    p = request(c, %{"replace" => replace})

    assert post(build_conn(), "/oauth/token", %{p | "code_verifier" => Client.random()})
           |> json_response(400)

    assert rpc(t, tool("lists", %{})).status == 200
    assert {:ok, req} = OAuth.authorize(c.p)

    assert {:error, :replacement} =
             OAuth.allow(c.user, %{req | client_id: "different"}, %{
               "mode" => "self",
               "replace" => replace
             })

    {:ok, agent} = Wx.Agents.create_identity(c.user, "Another", nil)

    assert {:error, :replacement} =
             OAuth.allow(c.user, req, %{
               "mode" => "agent",
               "agent" => agent.id,
               "replace" => %{agent.id => old.id}
             })

    fresh = tokens(p)
    assert rpc(t, tool("lists", %{})).status == 401
    assert rpc(second, tool("lists", %{})).status == 200
    assert rpc(fresh, tool("lists", %{})).status == 200
    assert length(OAuth.connections(c.user)) == 2
  end

  test "only the owner can remove permissions, immediately and across refresh", c do
    t = tokens(request(c, %{"wx:write" => "yes", "wx:share" => "yes"}))
    [app] = OAuth.connections(c.user)
    assert {:error, :not_found} = OAuth.remove_permission(user!("Other"), app.id, "wx:write")
    assert {:error, :forbidden} = OAuth.remove_permission(c.user, app.id, "wx:read")
    assert {:error, :forbidden} = OAuth.remove_permission(c.user, app.id, "unknown")

    assert build_conn()
           |> put_req_header("authorization", "Bearer " <> c.session)
           |> put("/api/v1/connections/" <> app.id, %{remove: "wx:write"})
           |> json_response(200)

    assert rpc(t, tool("add_task", %{list: "Inbox", title: "Not allowed"})).status == 403
    assert :ok = OAuth.remove_permission(c.user, app.id, "wx:share")
    assert rpc(t, tool("invite", %{})).status == 403
    assert rpc(t, tool("lists", %{})).status == 200

    refreshed =
      tokens(%{
        client_id: c.p["client_id"],
        grant_type: "refresh_token",
        refresh_token: t["refresh_token"],
        # Clients name the scopes they first got. The answer says what's left, and nothing breaks.
        scope: t["scope"]
      })

    assert refreshed["scope"] == "wx:read offline_access"
    assert rpc(refreshed, tool("invite", %{})).status == 403
  end

  test "a replacement is cancelled if the original was disconnected during sign-in", c do
    tokens(request(c, %{}))
    [original] = OAuth.connections(c.user)
    pending = request(c, %{"replace" => %{c.user.id => original.id}})
    OAuth.disconnect(c.user, original.id)
    assert post(build_conn(), "/oauth/token", pending) |> json_response(400)
    assert OAuth.connections(c.user) == []
  end

  test "settings changes an active connection in place and never offers to restore a scope", c do
    tokens(request(c, %{"wx:write" => "yes", "wx:share" => "yes"}))
    [app] = OAuth.connections(c.user)
    conn = build_conn() |> init_test_session(token: c.session)
    {:ok, view, _} = Phoenix.LiveViewTest.live(conn, "/app/settings/agents/apps/#{app.id}")
    row = "#app-#{app.id}"

    Phoenix.LiveViewTest.element(view, "#app-write-#{app.id}")
    |> Phoenix.LiveViewTest.render_change(%{"write" => "no"})

    # Read and write can't be chosen again here: that's the app's to ask for.
    assert Phoenix.LiveViewTest.has_element?(view, row <> " option[value=yes][disabled]")
    assert [%{scopes: ["wx:read", "wx:share", "offline_access"]}] = OAuth.connections(c.user)
  end

  test "deleting an agent revokes only its grants, including pending authorizations", c do
    personal = tokens(request(c, %{}))
    t = tokens(request(c, %{"mode" => "agent", "agent" => "new", "name" => "Bot"}))
    [agent] = Wx.Agents.list(c.user)
    pending = request(c, %{"mode" => "agent", "agent" => agent.id})
    assert :ok = Wx.Agents.delete(c.user, agent.id)
    assert rpc(t, tool("lists", %{})).status == 401
    assert post(build_conn(), "/oauth/token", pending) |> json_response(400)
    refute Wx.Repo.get(Wx.MCP.RefreshToken, Client.hash(t["refresh_token"]))
    assert rpc(personal, tool("lists", %{})).status == 200
    assert :ok = Wx.Accounts.delete_account(c.user)
    refute Wx.Repo.get(Wx.MCP.RefreshToken, Client.hash(personal["refresh_token"]))
    assert rpc(personal, tool("lists", %{})).status == 401
  end

  test "registered confidential clients must use their selected authentication", c do
    for method <- ~w(client_secret_basic client_secret_post) do
      reg =
        post(build_conn(), "/oauth/register", %{
          redirect_uris: [c.p["redirect_uri"]],
          token_endpoint_auth_method: method
        })
        |> json_response(201)

      id = reg["client_id"]
      p = request(%{c | p: Map.put(c.p, "client_id", id)}, %{})
      assert post(build_conn(), "/oauth/token", p) |> json_response(400)

      if method == "client_secret_post" do
        assert tokens(Map.put(p, "client_secret", reg["client_secret"]))["access_token"]
      else
        auth = "Basic " <> Base.encode64(id <> ":" <> reg["client_secret"])

        assert build_conn()
               |> put_req_header("authorization", auth)
               |> post("/oauth/token", Map.delete(p, "client_id"))
               |> json_response(200)
      end
    end
  end

  test "retirement keeps old links revocable, stops issuing secrets and preserves other feeds",
       c do
    previous = Application.fetch_env!(:wxnderlist, :mcp_legacy)
    on_exit(fn -> Application.put_env(:wxnderlist, :mcp_legacy, previous) end)
    {:ok, %{agent: old}} = Wx.Agents.create(c.user, "Old")
    {:ok, %{url: url}} = Wx.McpUrls.create(old, "connector")
    {:ok, _} = Wx.McpUrls.rotate_calendar(c.user)
    path = URI.parse(url).path
    {:ok, %{agent: agent, mcp_url: address}} = Wx.Agents.create(c.user, "New")
    assert address == OAuth.resource()
    assert Wx.McpUrls.list(agent) == []
    assert {:error, :still_enabled} = Wx.McpUrls.purge_retired_links()

    assert post(build_conn(), path, tool("lists", %{}))
           |> json_response(200)
           |> get_in(["result", "_meta", "notice"]) =~ address

    assert [%{mode: "legacy", last_used_at: %DateTime{}, id: id}] = OAuth.connections(c.user)
    OAuth.disconnect(c.user, id)
    assert post(build_conn(), path, tool("lists", %{})).status == 404
    Application.put_env(:wxnderlist, :mcp_legacy, :off)

    assert post(build_conn(), path, tool("lists", %{}))
           |> json_response(401)
           |> Map.fetch!("message") =~ address

    assert {:ok, 1} = Wx.McpUrls.purge_retired_links()
    assert Wx.McpUrls.has_calendar?(c.user)
  end

  test "old connector links are off unless the server keeps them (MCP_LEGACY=read)", c do
    previous = Application.fetch_env!(:wxnderlist, :mcp_legacy)
    on_exit(fn -> Application.put_env(:wxnderlist, :mcp_legacy, previous) end)
    {:ok, %{agent: old}} = Wx.Agents.create(c.user, "Old")
    {:ok, %{url: url}} = Wx.McpUrls.create(old, "connector")
    Application.delete_env(:wxnderlist, :mcp_legacy)

    assert Wx.Agents.legacy_mode() == :off
    assert post(build_conn(), URI.parse(url).path, tool("lists", %{})).status == 401
    assert OAuth.connections(c.user) == []
  end
end
