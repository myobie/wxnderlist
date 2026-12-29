defmodule WxWeb.SelfHostedDoorsTest do
  @moduledoc """
  Every way to get an account. On a self-hosted server each is shut to someone an admin hasn't
  added, says the same thing, and doesn't tell a stranger who has an account. The same
  requests on any other server work as ever.
  """
  use WxWeb.ConnCase, async: false
  import Wx.{SelfHostedHelpers, SyncHelpers}
  alias Wx.{Repo, SelfHosted, SignIn, User}

  @ask "Ask whoever runs this server to add you."

  # As a real server: it emails codes and never shows them.
  setup do
    setting(:dev_auth, false)
    :ok
  end

  # What's emailed here isn't waited for, so the mail comes to this process a moment later.
  defp emailed_code(to) do
    assert_receive {:email, %{to: [{_, ^to}], subject: "Your Wxnderlist code: " <> code}}, 2_000
    code
  end

  defp token(link), do: link |> String.split("/") |> List.last()
  defp people, do: Repo.aggregate(User, :count)
  defp api(path, body), do: build_conn() |> post(path, body)

  test "on any other server: a code, a link, trying it, an invitation to nobody and an API account work as they did" do
    reply = api("/api/sign_in", %{email: "new@example.com"}) |> json_response(200)
    assert reply == %{"sent" => true}
    assert %{"new_user" => true} = api("/api/sign_in/verify", %{email: "new@example.com", code: emailed_code("new@example.com")}) |> json_response(200)
    {:ok, link} = SignIn.link_for("other@example.com")
    assert %{"new_user" => true} = api("/api/sign_in/link", %{token: token(link)}) |> json_response(200)
    assert %{"token" => _} = api("/api/try", %{}) |> json_response(200)
    assert build_conn() |> get("/sign_in") |> html_response(200) =~ "Signing in creates your account"
    ann = user!("ann")
    list = list!(ann)
    assert {:ok, %{emailed: "nobody@example.com"}} = Wx.Api.Router.request("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => "nobody@example.com"}, ann)
    # No page for people, whoever asks.
    Repo.update_all(User, set: [server_admin: true])
    conn = build_conn() |> Plug.Test.init_test_session(%{token: Wx.Accounts.issue_token(ann)})
    for conn <- [conn, build_conn()], page <- ["", "/new", "/server", "/#{ann.id}"], do: assert(conn |> get("/app/settings/people" <> page) |> html_response(404) == "Not Found")
    refute conn |> get("/app/settings") |> html_response(200) =~ "/app/settings/people"
  end

  describe "self-hosted" do
    setup do
      self_host()
      ann = admin!("Ann")
      %{ann: ann, count: people()}
    end

    test "email codes on the web and in the apps: an unknown address goes through the same steps, gets no email, and can't get in", %{ann: ann, count: count} do
      [known, unknown] =
        for email <- [ann.email, "stranger@example.com"] do
          asked = api("/api/sign_in", %{email: email}) |> json_response(200)
          wrong = api("/api/sign_in/verify", %{email: email, code: "nope"}) |> json_response(401)
          page = build_conn() |> post("/sign_in", %{"email" => email}) |> html_response(200)
          tried = build_conn() |> post("/sign_in/verify", %{"email" => email, "code" => "nope"}) |> html_response(200)
          clean = fn html -> html |> String.replace(email, "<email>") |> String.replace(~r/name="(_csrf_token|csrf-token)"[^>]*>/, "") end
          {asked, wrong, clean.(page), clean.(tried)}
        end

      assert known == unknown
      assert elem(known, 0) == %{"sent" => true, "message" => SelfHosted.code_sent()}
      assert elem(known, 2) =~ @ask

      # Two asked for, two sent, to the one who's here.
      assert_receive {:email, %{to: [{_, "ann@example.com"}]}}, 2_000
      assert_receive {:email, %{to: [{_, "ann@example.com"}]}}, 2_000
      refute_receive {:email, _}, 100

      # As many tries an hour for either.
      for email <- [ann.email, "stranger@example.com"] do
        statuses = for _ <- 1..4, do: api("/api/sign_in", %{email: email}).status
        assert statuses == [200, 200, 200, 429]
      end

      assert people() == count
    end

    test "even with the right code or link, an unknown address is told to ask", %{count: count} do
      ask = fn -> {:ok, %{code: code, link: link}} = SignIn.start("stranger@example.com"); {code, link} end
      {code, _} = ask.()
      assert %{"error" => "closed", "message" => @ask} = api("/api/sign_in/verify", %{email: "stranger@example.com", code: code, name: "S"}) |> json_response(403)
      # Used up.
      assert api("/api/sign_in/verify", %{email: "stranger@example.com", code: code}) |> json_response(401)

      {code, _} = ask.()
      assert build_conn() |> post("/sign_in/verify", %{"email" => "stranger@example.com", "code" => code}) |> html_response(200) =~ @ask
      {_, link} = ask.()
      assert %{"message" => @ask} = api("/api/sign_in/link", %{token: link}) |> json_response(403)
      {_, link} = ask.()
      assert build_conn() |> post("/sign_in/" <> link) |> html_response(200) =~ @ask
      assert people() == count
    end

    test "a sign-in link is only made for someone who's here, and one from before the server was closed makes nobody", %{ann: ann, count: count} do
      assert {:error, {:invalid, "stranger@example.com isn't on this server yet."}} = SignIn.link_for("stranger@example.com")
      Application.put_env(:wxnderlist, :self_hosted, false)
      {:ok, old} = SignIn.link_for("stranger@example.com")
      Application.put_env(:wxnderlist, :self_hosted, true)
      assert {:error, :closed} = SignIn.finish_link(token(old))
      assert people() == count

      {:ok, link} = SignIn.link_for(ann.email)
      assert build_conn() |> post("/sign_in/" <> token(link)) |> redirected_to() =~ "/app"
    end

    test "a link an admin made doesn't show in the answer to a code, or in how many can be asked for", %{ann: ann} do
      for _ <- 1..6, do: {:ok, _} = SignIn.link_for(ann.email)
      [known, unknown] = for e <- [ann.email, "stranger@example.com"], do: api("/api/sign_in/verify", %{email: e, code: "123456"}) |> json_response(401)
      assert known == unknown
      assert %{"sent" => true} = api("/api/sign_in", %{email: ann.email}) |> json_response(200)
    end

    test "someone who was added signs in with an emailed code", %{ann: ann} do
      assert %{"sent" => true} = api("/api/sign_in", %{email: ann.email}) |> json_response(200)
      assert %{"user_id" => id, "new_user" => true} = api("/api/sign_in/verify", %{email: ann.email, code: emailed_code(ann.email)}) |> json_response(200)
      assert id == ann.id
    end

    test "trying it without an account, and a guest from before adding an email", %{count: count} do
      assert %{"message" => @ask} = api("/api/try", %{}) |> json_response(404)
      assert {:error, :off} = Wx.Guests.create({127, 0, 0, 1})
      assert people() == count

      Application.put_env(:wxnderlist, :self_hosted, false)
      {:ok, %{user: guest, token: token}} = Wx.Guests.create({127, 0, 0, 9})
      Application.put_env(:wxnderlist, :self_hosted, true)
      as_guest = fn path, body -> Wx.Api.Router.request("POST", "users/#{guest.id}/#{path}", body, guest) end
      assert {:error, 422, %{message: @ask}} = as_guest.("email_code", %{"email" => "stranger@example.com"})
      assert {:error, 422, %{message: @ask}} = as_guest.("email", %{"email" => "stranger@example.com", "code" => "123456"})
      assert {:error, 422, %{message: @ask}} = as_guest.("apple", %{"identity_token" => "x"})
      # It keeps what it has.
      assert Wx.Accounts.user_for_token(token).id == guest.id
    end

    test "an invite link opened signed out goes to signing in, which is shut", %{ann: ann, count: count} do
      list = list!(ann)
      {:ok, link} = Wx.InviteLinks.create(ann, %{"list_id" => list.id})
      %{token: join} = Wx.InviteLinks.json(link)
      conn = get(build_conn(), "/join/" <> join)
      assert redirected_to(conn) == "/sign_in"
      {:ok, %{code: code}} = SignIn.start("stranger@example.com")
      assert conn |> recycle() |> post("/sign_in/verify", %{"email" => "stranger@example.com", "code" => code}) |> html_response(200) =~ @ask
      assert people() == count

      # Someone who's here signs in and goes on to join.
      ben = person!("Ben")
      {:ok, link} = SignIn.link_for(ben.email)
      assert conn |> recycle() |> post("/sign_in/" <> token(link)) |> redirected_to() == "/join/" <> join
    end

    test "an emailed invitation from before (it makes the account elsewhere) only signs in here", %{ann: ann, count: count} do
      list = list!(ann)
      Application.put_env(:wxnderlist, :self_hosted, false)
      {:ok, %{emailed: _}} = Wx.Api.Router.call("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => "stranger@example.com"}, ann)
      Application.put_env(:wxnderlist, :self_hosted, true)
      [link] = Wx.Repo.all(Wx.InviteLink) |> Enum.filter(&(&1.email == "stranger@example.com"))
      join = Wx.InviteLinks.emailed_url(link) |> String.split("/join/") |> List.last()
      assert {:error, :not_found} = Wx.InviteLinks.newcomer(join)
      assert build_conn() |> get("/join/" <> join) |> redirected_to() == "/sign_in"
      assert build_conn() |> post("/join/" <> join) |> redirected_to() == "/sign_in"
      assert people() == count
    end

    test "connecting an assistant and allowing wx: both sign in first, and it's shut", %{ann: ann, count: count} do
      conn = get(build_conn(), "/connect")
      assert redirected_to(conn) == "/sign_in"
      {:ok, %{code: code}} = SignIn.start("stranger@example.com")
      assert conn |> recycle() |> post("/sign_in/verify", %{"email" => "stranger@example.com", "code" => code}) |> html_response(200) =~ @ask

      # A real client, so a refusal can't come from a bad request instead: with no account the
      # assistant is sent to sign in, which is shut; someone with an account is asked (the control).
      uri = "https://client.example/callback"
      reg = build_conn() |> post("/oauth/register", %{client_name: "Claude", redirect_uris: [uri]}) |> json_response(201)
      p = %{"client_id" => reg["client_id"], "redirect_uri" => uri, "response_type" => "code", "scope" => "wx:read offline_access",
            "resource" => Wx.MCP.OAuth.resource(), "code_challenge_method" => "S256", "code_challenge" => String.duplicate("a", 43)}
      grants = Repo.aggregate(Wx.MCP.Grant, :count)
      assert build_conn() |> get("/oauth/authorize", p) |> redirected_to() =~ "/sign_in"
      session = Wx.Accounts.issue_token(ann, "Browser")
      assert build_conn() |> init_test_session(token: session) |> get("/oauth/authorize", p) |> html_response(200) =~ "As me"
      assert build_conn() |> put_req_header("content-type", "application/json") |> post("/mcp", "{}") |> response(401)
      assert people() == count
      assert Repo.aggregate(Wx.MCP.Grant, :count) == grants
    end

    test "an agent is still made by its person, and can't be one", %{ann: ann} do
      assert {:ok, %{agent: agent}} = Wx.Agents.create(ann, "Helper")
      refute Wx.People.admin?(reload(agent))
      assert {:error, {:invalid, _}} = Wx.People.add(:command_line, agent.email, "Helper", admin: true)
    end

    test "inviting an address that isn't here makes no account and sends no email, and says what to do", %{ann: ann, count: count} do
      ben = person!("Ben")
      [anns, bens] = for u <- [ann, ben], do: list!(u)
      invite = fn by, list, email -> Wx.Api.Router.request("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => email}, by) end
      ask_admin = "They aren't on this server yet. Ask an admin to add them."

      assert {:error, 422, %{message: ^ask_admin}} = invite.(ben, bens, "stranger@example.com")
      assert {:error, 422, %{message: message}} = invite.(ann, anns, "stranger@example.com")
      assert message == SelfHosted.not_here_admin()

      {:ok, %{object: folder}} = Wx.Api.Router.request("POST", "shared_folders", %{"id" => Wx.UUIDv7.generate(), "title" => "F"}, ben)
      assert {:error, 422, %{message: ^ask_admin}} = Wx.Api.Router.request("POST", "folder_memberships", %{"id" => Wx.UUIDv7.generate(), "shared_folder_id" => folder.id, "email" => "stranger@example.com"}, ben)

      # Someone who blocked them answers the same as nobody.
      cat = person!("Cat")
      {:ok, _} = Wx.Blocks.create(cat, %{"id" => Wx.UUIDv7.generate(), "blocked_user_id" => ben.id})
      assert {:error, 422, %{message: ^ask_admin}} = invite.(ben, bens, cat.email)
      # No invitation emailed to anyone here.
      assert Enum.all?(Wx.Repo.all(Wx.InviteLink), &is_nil(&1.email))

      # A list that isn't there is still that.
      assert {:error, 404, _} = invite.(ben, %{id: Wx.UUIDv7.generate()}, "stranger@example.com")
      refute_receive {:email, _}, 50
      assert people() == count + 2
    end

    test "the development sign-in, and anything that makes an account without saying it's an admin", %{ann: ann, count: count} do
      Application.put_env(:wxnderlist, :dev_auth, true)
      assert %{"message" => @ask} = api("/api/dev/session", %{email: "stranger@example.com"}) |> json_response(403)
      assert %{"token" => _} = api("/api/dev/session", %{email: ann.email}) |> json_response(200)
      assert {:error, :closed} = Wx.Accounts.create_user(%{"email" => "stranger@example.com", "name" => "S"})
      assert people() == count
    end

    test "the server's own provider (OIDC): only for someone in the group an admin named", %{ann: ann, count: count} do
      come = fn claims ->
        Wx.FakeOIDC.answer(claims: Map.merge(%{"sub" => "stranger", "email" => "stranger@example.com"}, claims))
        sent = get(%{build_conn() | host: WxWeb.Endpoint.host()}, "/auth/oidc")
        {_, params} = sent |> redirected_to() |> Wx.FakeOIDC.approve()
        sent |> recycle() |> get("/auth/oidc/callback", params)
      end

      Wx.FakeOIDC.start!(group: "family")
      assert come.(%{"groups" => ["work"]}) |> html_response(200) =~ @ask
      assert come.(%{"groups" => ["family"], "email_verified" => false}) |> get_session(:token) == nil
      # An admin's account isn't opened by its email, in the group or not.
      assert come.(%{"groups" => ["family"], "email" => ann.email}) |> get_session(:token) == nil
      assert people() == count
      # The control: in the group, with a checked email.
      assert come.(%{"groups" => ["family"]}) |> get_session(:token)
      assert people() == count + 1
    end

    test "adding an email to your account needs you signed in, and makes no account", %{ann: ann, count: count} do
      {:ok, %{sent: true}} = Wx.UserEmails.start(ann, "ann@work.example")
      assert_receive {:email, %{to: [{_, "ann@work.example"}], text_body: text}}, 2_000
      [path] = Regex.run(~r{/account/emails/\S+}, text)
      conn = post(build_conn(), path)
      assert redirected_to(conn) == path
      assert conn |> recycle() |> get(path) |> redirected_to() == "/sign_in"
      assert people() == count and Wx.Accounts.get_user_by_email("ann@work.example") == nil
    end
  end

  test "the sign-in page says who to ask" do
    self_host()
    html = build_conn() |> get("/sign_in") |> html_response(200)
    assert html =~ "No account? " <> @ask
    # Whoever runs the server sets its rules, not our Terms.
    refute html =~ "wxnderlist.app/terms"
    refute html =~ "creates your account"
  end
end
