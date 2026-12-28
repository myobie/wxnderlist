defmodule WxWeb.AgentSignInTest do
  @moduledoc "`wx login --agent`: wx asks, its owner allows it in a browser, and wx's own token becomes the agent's."
  use WxWeb.ConnCase, async: true

  import Wx.SyncHelpers
  alias Wx.{Accounts, AgentSignIn, Agents, Repo}

  setup do
    ann = user!("ann")
    {:ok, %{agent: agent}} = Agents.create(ann, "Garden", "claude")
    %{ann: ann, agent: agent, token: secret()}
  end

  defp secret, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp api(path, params), do: build_conn() |> put_req_header("content-type", "application/json") |> post("/api/sign_in/" <> path, Jason.encode!(params))
  defp start!(token, agent \\ nil), do: api("agent", %{token: token, agent: agent, device: "Ann's Mac"}) |> json_response(200)
  defp status(token), do: Atom.to_string(AgentSignIn.wait(token, 0))
  defp browser(user), do: build_conn() |> Plug.Test.init_test_session(%{token: Accounts.issue_token(user, "Web")})
  defp answer(conn, code, params), do: post(conn, "/connect/#{code}", params)

  test "allowing it makes wx's token that agent's, and nothing before that", %{ann: ann, agent: agent, token: token} do
    reply = start!(token, agent.id)
    assert reply["code"] =~ ~r/\A[B-Z]{4}-[B-Z]{4}\z/ and reply["expires_in"] == 900
    assert Accounts.user_for_token(token) == nil and status(token) == "waiting"

    page = browser(ann) |> get("/connect/#{reply["code"]}") |> html_response(200)
    assert page =~ reply["code"] and page =~ "Ann&#39;s Mac" and page =~ ~s(name="agent" value="#{agent.id}")
    # The page never has the token, nor its hash.
    refute page =~ token

    assert browser(ann) |> answer(reply["code"], %{decision: "allow", agent: agent.id}) |> html_response(200) =~ "signed in as"
    assert Accounts.user_for_token(token).id == agent.id
    assert api("agent/wait", %{token: token}) |> json_response(200) == %{"status" => "allowed"}
    assert [%{name: "wx on Ann's Mac"}] = Agents.sign_ins(agent)
    assert Enum.any?(Wx.Security.events(ann), &(&1.kind == "agent_signed_in"))

    # It works once: nobody can allow it again, for another agent.
    assert browser(ann) |> answer(reply["code"], %{decision: "allow", agent: "new", name: "Other"}) |> html_response(200) =~ "isn&#39;t waiting any more"
    assert length(Agents.list(ann)) == 1
  end

  test "wx hears the answer as it's given, without asking again", %{ann: ann, agent: agent, token: token} do
    %{"code" => code} = start!(token)
    waiting = Task.async(fn -> AgentSignIn.wait(token, 20_000) end)
    # Wait until it's listening, so this can't pass on the first look.
    topic = "agent_sign_in:" <> Base.url_encode64(Accounts.hash_token(token))
    wait_until(fn -> Registry.lookup(Wx.PubSub, topic) != [] end)
    {:ok, _} = AgentSignIn.allow(ann, code, agent.id)
    assert Task.await(waiting, 5_000) == :allowed
  end

  test "cancelled, too old, or never asked: no sign-in", %{ann: ann, agent: agent, token: token} do
    %{"code" => code} = start!(token)
    assert browser(ann) |> answer(code, %{decision: "cancel"}) |> html_response(200) =~ "Not allowed"
    assert status(token) == "denied" and AgentSignIn.allow(ann, code, agent.id) == {:error, :gone}

    old = secret()
    %{"code" => code} = start!(old)
    Repo.update_all(AgentSignIn.Request, set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])
    assert status(old) == "expired" and AgentSignIn.allow(ann, code, agent.id) == {:error, :gone}
    assert browser(ann) |> get("/connect/#{code}") |> html_response(200) =~ "run wx login again"
    AgentSignIn.prune()
    assert Repo.all(AgentSignIn.Request) == []

    assert status(secret()) == "expired"
    assert Accounts.user_for_token(token) == nil and Accounts.user_for_token(old) == nil
  end

  test "only for an agent of yours: someone else's, or you yourself, is refused", %{ann: ann, agent: agent, token: token} do
    bob = user!("bob")
    %{"code" => code} = start!(token, agent.id)
    # Signed in as the wrong person: it says so, and chooses nothing.
    page = browser(bob) |> get("/connect/#{code}") |> html_response(200)
    assert page =~ "isn&#39;t one of yours" and not (page =~ "Garden")

    for choice <- [agent.id, bob.id, ann.id, "", "nonsense"] do
      assert browser(bob) |> answer(code, %{decision: "allow", agent: choice}) |> html_response(200) =~ "Choose one of your agents"
    end

    assert AgentSignIn.allow(agent, code, agent.id) == {:error, :gone}
    assert status(token) == "waiting" and Accounts.user_for_token(token) == nil
  end

  test "the page says when wx asked, and when that was from another network (someone else's request, sent to you)", %{ann: ann, agent: agent} do
    from = fn conn, ip -> %{conn | remote_ip: ip} end

    ask = fn ip, agent ->
      token = secret()
      conn = build_conn() |> from.(ip) |> put_req_header("content-type", "application/json")
      %{"code" => code} = conn |> post("/api/sign_in/agent", Jason.encode!(%{token: token, agent: agent, device: "Mac"})) |> json_response(200)
      code
    end

    open = fn code, ip -> browser(ann) |> from.(ip) |> get("/connect/#{code}") |> html_response(200) end

    for wanted <- [nil, agent.id] do
      code = ask.({203, 0, 113, 7}, wanted)
      assert open.(code, {198, 51, 100, 1}) =~ "another network"
      page = open.(code, {203, 0, 113, 7})
      assert page =~ "It asked just now." and not (page =~ "another network")
    end

    # One home's computers share the first half of an IPv6 address.
    code = ask.({0x2001, 0xDB8, 1, 2, 3, 4, 5, 6}, nil)
    refute open.(code, {0x2001, 0xDB8, 1, 2, 9, 9, 9, 9}) =~ "another network"
    assert open.(code, {0x2001, 0xDB8, 1, 3, 3, 4, 5, 6}) =~ "another network"

    # Kept only as a keyed hash, and a request from before this was kept says nothing about it.
    assert Enum.all?(Repo.all(AgentSignIn.Request), &(byte_size(&1.network) == 32))
    Repo.update_all(AgentSignIn.Request, set: [network: nil, created_at: DateTime.add(DateTime.utc_now(), -190)])
    page = open.(code, {198, 51, 100, 1})
    assert page =~ "It asked 3 minutes ago." and not (page =~ "another network")
  end

  test "by name, or a new agent", %{ann: ann, agent: agent, token: token} do
    %{"code" => code} = start!(token, "garden")
    # One of yours by that name: its own screen, nothing new to make, and allowing it signs in as it.
    page = browser(ann) |> get("/connect/#{code}") |> html_response(200)
    assert page =~ "Sign in as <bdi>Garden</bdi>" and page =~ "Nothing new is made"
    assert page =~ ~s(name="agent" value="#{agent.id}") and not (page =~ ~s(name="name"))
    assert browser(ann) |> answer(code, %{decision: "allow", agent: agent.id}) |> html_response(200) =~ "signed in as"
    assert Accounts.user_for_token(token).id == agent.id

    other = secret()
    %{"code" => code} = start!(other, "Builder")
    page = browser(ann) |> get("/connect/#{code}") |> html_response(200)
    assert page =~ "a new agent" and page =~ ~s(name="name" value="Builder") and not (page =~ "<option")
    assert browser(ann) |> answer(code, %{decision: "allow", agent: "new", name: " "}) |> html_response(200) =~ "Give the agent a name"
    assert browser(ann) |> answer(code, %{decision: "allow", agent: "new", name: "Builder"}) |> html_response(200) =~ "Builder"
    assert %{name: "Builder", owner_id: owner} = Accounts.user_for_token(other)
    assert owner == ann.id
  end

  test "opened before signing in, it comes back to the request; a typed code works in any case", %{ann: ann, token: token} do
    %{"code" => code} = start!(token)
    conn = build_conn() |> get("/connect/#{code}")
    assert redirected_to(conn) == "/sign_in"
    assert conn |> get("/sign_in") |> html_response(200) =~ "let wx sign in"
    {:ok, %{code: emailed}} = Wx.SignIn.start(ann.email, ip: "127.0.0.1")
    conn = post(conn, "/sign_in/verify", %{email: ann.email, code: emailed})
    assert redirected_to(conn) == "/connect/#{code}"

    typed = code |> String.downcase() |> String.replace("-", " ")
    assert browser(ann) |> get("/connect?" <> URI.encode_query(code: typed)) |> redirected_to() == "/connect/#{code}"
    assert browser(ann) |> get("/connect?code=nope") |> html_response(200) =~ "That isn&#39;t a code"
    assert browser(ann) |> get("/connect") |> html_response(200) =~ "Enter the code"
  end

  test "a short or repeated token is refused, and the form needs its own page's token", %{ann: ann, agent: agent, token: token} do
    assert api("agent", %{token: "short"}) |> json_response(422)
    assert api("agent", %{}) |> json_response(422)
    %{"code" => code} = start!(token)
    assert api("agent", %{token: token}) |> json_response(422)

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      browser(ann) |> put_private(:plug_skip_csrf_protection, false) |> answer(code, %{decision: "allow", agent: agent.id})
    end
  end

  test "your agent's sign-ins are yours to end, nobody else's", %{ann: ann, agent: agent, token: token} do
    %{"code" => code} = start!(token)
    {:ok, _} = AgentSignIn.allow(ann, code, agent.id)
    # Listed at once, before wx has used it.
    [%{id: id}] = Agents.sign_ins(agent)
    assert {:error, 404, _} = Wx.Api.Router.call("DELETE", "agents/#{agent.id}/sign_ins/#{id}", %{}, user!("bob"))
    assert Accounts.user_for_token(token)
    assert {:ok, _} = Wx.Api.Router.call("DELETE", "agents/#{agent.id}/sign_ins/#{id}", %{}, ann)
    assert Accounts.user_for_token(token) == nil
  end

  defp wait_until(check, left \\ 200) do
    cond do
      check.() -> :ok
      left == 0 -> flunk("never happened")
      true -> Process.sleep(10) && wait_until(check, left - 1)
    end
  end

  test "the page that allows it, with its code in the address, isn't in the request log" do
    level = fn path -> WxWeb.Endpoint.log_level(Phoenix.ConnTest.build_conn(:get, path)) end
    assert level.("/connect/ABCD-EFGH") == false
    assert level.("/connect") == :info
  end

  test "waiting to be allowed is limited for each network" do
    ip = {203, 0, 113, 77}
    wait = fn -> %{build_conn() | remote_ip: ip} |> put_req_header("content-type", "application/json") |> post("/api/sign_in/agent/wait", Jason.encode!(%{token: "nobody's"})) end
    assert wait.().status == 200
    # All but one of the rest at once.
    :ok = Wx.Rates.check(:agent_sign_in_wait, [network: ip], amount: 3998)
    assert [wait.().status, wait.().status] == [200, 429]
  end
end
