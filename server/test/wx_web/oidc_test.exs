defmodule WxWeb.OIDCTest do
  # Not async: a self-hosted server is the app's setting.
  use WxWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Wx.{SelfHostedHelpers, SyncHelpers}
  alias Wx.{FakeOIDC, Repo, User}

  @ask "Ask whoever runs this server to add you."

  setup do
    self_host()
    setting(:dev_auth, false)
    :ok
  end

  # A browser at the server's own name (at another, signing in starts by moving there).
  defp browser, do: %{build_conn() | host: WxWeb.Endpoint.host()}

  # The whole round trip in one browser: to the provider, approved there, and back.
  defp round_trip(conn \\ browser(), change \\ & &1) do
    sent = get(conn, "/auth/oidc")
    {_, params} = sent |> redirected_to() |> FakeOIDC.approve()
    sent |> recycle() |> get("/auth/oidc/callback", change.(params))
  end

  defp said(conn), do: html_response(conn, 200)
  defp person_of(conn), do: conn |> get_session(:token) |> Wx.Accounts.user_for_token()
  defp signed_in(user), do: browser() |> init_test_session(token: Wx.Accounts.issue_token(user, "Safari on Mac"))
  defp people, do: Repo.aggregate(User, :count)
  defp log(user), do: user |> Wx.Security.events() |> Enum.map(&Wx.Security.describe/1)

  describe "whose account it is" do
    test "someone an admin added, by their email the first time and by the provider's id after" do
      FakeOIDC.start!()
      ann = person!("Ann")
      conn = round_trip()
      assert redirected_to(conn) =~ "/app"
      assert person_of(conn).id == ann.id
      assert ["Signed in" <> how, "Linked Pocket ID" | _] = log(ann)
      assert how =~ "with Pocket ID"

      # Their address changed at the provider: still them.
      FakeOIDC.answer(claims: %{"email" => "avery@example.com"})
      assert person_of(round_trip()).id == ann.id
      assert people() == 1
      # An existing account hears about the new sign-in.
      assert_receive {:email, %{subject: "New sign-in to Wxnderlist", text_body: text}}, 2_000
      assert text =~ "with Pocket ID"
    end

    test "an email the provider hasn't verified is nobody's" do
      FakeOIDC.start!(group: "family")
      person!("Ann")
      for verified <- [false, "false", nil] do
        FakeOIDC.answer(claims: %{"email_verified" => verified, "groups" => ["family"]})
        assert said(round_trip()) =~ "hasn&#39;t checked your email address"
      end
      # And makes no account.
      FakeOIDC.answer(claims: %{"email" => "new@example.com", "email_verified" => false, "groups" => ["family"]})
      assert said(round_trip()) =~ "hasn&#39;t checked your email address"
      assert people() == 1
    end

    test "with an unverified email, the answer is the same whether or not the address has an account" do
      person!("Ann")
      FakeOIDC.start!()

      for group <- [nil, "family"] do
        setting(:oidc, Keyword.put(Application.get_env(:wxnderlist, :oidc), :group, group))

        [ann, nobody] =
          for email <- ["ann@example.com", "nobody@example.com"] do
            FakeOIDC.answer(claims: %{"email" => email, "email_verified" => false, "groups" => ["other"]})
            said(round_trip())
          end

        assert ann =~ "hasn&#39;t checked your email address"
        assert nobody =~ "hasn&#39;t checked your email address"
      end
    end

    test "with OIDC_TRUST_EMAIL, an email the provider doesn't call verified counts, but still never for an admin's account" do
      FakeOIDC.start!(group: "family", trust_email: true)
      ann = person!("Ann")
      ben = admin!("Ben")
      FakeOIDC.answer(claims: %{"email_verified" => nil})
      assert person_of(round_trip()).id == ann.id
      FakeOIDC.answer(claims: %{"sub" => "someone-else", "email_verified" => false})
      assert said(round_trip()) =~ "linked to someone else"
      FakeOIDC.answer(claims: %{"sub" => "ben-1", "email" => ben.email, "email_verified" => false})
      assert said(round_trip()) =~ "an admin of this server"
      FakeOIDC.answer(claims: %{"sub" => "cam-1", "email" => "cam@example.com", "email_verified" => false, "groups" => ["family"]})
      assert person_of(round_trip()).email == "cam@example.com"
    end

    test "never an admin's by its email: they link it in Settings, and then it signs them in" do
      FakeOIDC.start!()
      ann = admin!("Ann")
      assert said(round_trip()) =~ "an admin of this server"
      assert reload(ann).oidc_sub == nil

      linking = ann |> signed_in() |> post("/auth/oidc/link")
      {_, params} = linking |> redirected_to() |> FakeOIDC.approve()
      done = linking |> recycle() |> get("/auth/oidc/callback", params)
      assert redirected_to(done) == "/app/settings/account"
      assert person_of(done).id == ann.id
      assert_receive {:email, %{subject: "A way to sign in to your Wxnderlist account changed", text_body: text}}, 2_000
      assert text =~ "Linked Pocket ID."
      assert person_of(round_trip()).id == ann.id
    end

    test "an address given to someone new at the provider doesn't get the old one's account" do
      FakeOIDC.start!()
      ann = person!("Ann")
      round_trip()
      FakeOIDC.answer(claims: %{"sub" => "someone-else"})
      conn = round_trip()
      assert said(conn) =~ "linked to someone else"
      assert get_session(conn, :token) == nil
      assert reload(ann).oidc_sub == "ann-1"
    end

    test "with another provider in its place, the email finds them again" do
      FakeOIDC.start!()
      ann = person!("Ann")
      Repo.update_all(User, set: [oidc_issuer: "https://old.example.com", oidc_sub: "ann-1"])
      assert person_of(round_trip()).id == ann.id
    end

    test "an agent's address is nobody's" do
      FakeOIDC.start!(group: "family")
      {:ok, %{agent: agent}} = Wx.Agents.create(person!("Ben"), "Helper")
      FakeOIDC.answer(claims: %{"email" => agent.email, "groups" => ["family"]})
      assert get_session(round_trip(), :token) == nil
    end
  end

  describe "making accounts" do
    test "only for someone in the group an admin named; never an admin" do
      FakeOIDC.start!(group: "family")
      for groups <- [nil, [], ["work"], "families", ["Family"], %{"family" => true}] do
        FakeOIDC.answer(claims: %{"groups" => groups})
        assert said(round_trip()) =~ "you aren&#39;t in the group that can use this server"
      end
      assert people() == 0

      FakeOIDC.answer(claims: %{"groups" => ["work", "family"]})
      conn = round_trip()
      ann = person_of(conn)
      assert {ann.name, ann.email, ann.server_admin} == {"Ann Avery", "ann@example.com", false}
      assert Enum.any?(log(ann), &(&1 == "Pocket ID added you to this server"))
      assert people() == 1
      # Back again: the same account.
      assert person_of(round_trip()).id == ann.id
    end

    test "groups under another name (OIDC_GROUPS_CLAIM), in the token or where the rest is asked for; `groups` no longer counts" do
      claim = "https://example.com/groups"
      FakeOIDC.start!(group: "family", groups_claim: claim)
      FakeOIDC.answer(claims: %{"groups" => ["family"]})
      assert said(round_trip()) =~ "you aren&#39;t in the group that can use this server"
      FakeOIDC.answer(claims: %{claim => ["work"], "groups" => ["family"]})
      assert said(round_trip()) =~ "you aren&#39;t in the group that can use this server"
      assert people() == 0

      FakeOIDC.answer(claims: %{claim => ["work", "family"]})
      assert person_of(round_trip()).email == "ann@example.com"

      # Only the groups are missing from the token.
      FakeOIDC.answer(claims: %{"sub" => "ben-1", "email" => "ben@example.com"},
        userinfo: %{"sub" => "ben-1", "email" => "ben@example.com", "email_verified" => true, claim => "family"})
      assert person_of(round_trip()).email == "ben@example.com"
      assert people() == 2
    end

    test "a scope named as the groups' claim is asked for when the provider has it" do
      asked = fn -> (browser() |> get("/auth/oidc") |> redirected_to() |> URI.parse()).query |> URI.decode_query() |> Map.fetch!("scope") |> String.split() end
      FakeOIDC.start!([group: "family", groups_claim: "roles"], %{scopes_supported: ~w(openid profile email roles)})
      assert asked.() == ~w(openid profile email roles)
      # One it doesn't list isn't: some providers refuse the sign-in.
      setting(:oidc, Keyword.put(Application.get_env(:wxnderlist, :oidc), :groups_claim, "teams"))
      assert asked.() == ~w(openid profile email)
    end

    test "with no group named, nobody, whatever groups they're in" do
      FakeOIDC.start!()
      FakeOIDC.answer(claims: %{"groups" => ["family", ""]})
      assert said(round_trip()) =~ @ask
      assert people() == 0
    end

    test "with no name from the provider, it asks for one" do
      FakeOIDC.start!(group: "family")
      FakeOIDC.answer(claims: %{"name" => nil, "groups" => "family"})
      assert redirected_to(round_trip()) == "/welcome"
    end

    test "a provider that gives only the id in its token is asked for the rest" do
      FakeOIDC.start!(group: "family")
      FakeOIDC.answer(claims: %{"email" => nil, "email_verified" => nil, "name" => nil, "groups" => nil},
        userinfo: %{sub: "ann-1", email: "Ann@Example.com", email_verified: true, name: "Ann", groups: ["family"]})
      assert person_of(round_trip()).email == "ann@example.com"

      # Only whether the email is verified is missing.
      FakeOIDC.answer(claims: %{"email" => "ben@example.com", "email_verified" => nil, "sub" => "ben-1", "groups" => ["family"]},
        userinfo: %{sub: "ben-1", email: "ben@example.com", email_verified: true})
      assert person_of(round_trip()).email == "ben@example.com"
      FakeOIDC.answer(claims: %{"email" => nil, "email_verified" => nil, "groups" => nil})

      # Its answer has to be about the same person.
      FakeOIDC.answer(userinfo: %{sub: "ben-1", email: "ben@example.com", email_verified: true, groups: ["family"]})
      assert get_session(round_trip(), :token) == nil
      assert people() == 2
    end

    test "a provider that lists signed ways to prove who we are still gets the secret, also for a request sent beforehand" do
      # As Okta says about itself.
      FakeOIDC.start!([group: "family"], %{
        token_endpoint_auth_methods_supported: ~w(client_secret_basic client_secret_post client_secret_jwt private_key_jwt none),
        token_endpoint_auth_signing_alg_values_supported: ~w(HS256 HS384 HS512 RS256),
        pushes: true
      })
      FakeOIDC.answer(claims: %{"groups" => ["family"]})
      assert browser() |> get("/auth/oidc") |> redirected_to() =~ "request_uri="
      assert person_of(round_trip()).email == "ann@example.com"
    end
  end

  describe "answers that aren't right" do
    setup do
      FakeOIDC.start!()
      person!("Ann")
      :ok
    end

    test "a token for someone else, from someone else, too old, unsigned or signed by another key" do
      now = System.system_time(:second)

      for wrong <- [
            [claims: %{"aud" => "another-app"}],
            [claims: %{"aud" => ["wx", "another-app"]}],
            [claims: %{"iss" => "https://evil.example.com"}],
            [claims: %{"exp" => now - 3600, "iat" => now - 7200}],
            [claims: %{"nonce" => "another"}],
            [claims: %{"nonce" => nil}],
            [claims: %{"sub" => nil}],
            [sign_with: FakeOIDC.other_key()],
            [sign_with: :none]
          ] do
        before = Agent.get(FakeOIDC, & &1)
        FakeOIDC.answer(wrong)
        conn = round_trip()
        assert said(conn) =~ "didn&#39;t work", inspect(wrong)
        assert get_session(conn, :token) == nil
        FakeOIDC.answer(claims: before.claims, sign_with: before.sign_with)
      end

      # The control: the usual one signs in.
      assert person_of(round_trip())
    end

    test "only the browser that started can finish, once" do
      sent = get(browser(), "/auth/oidc")
      {_, params} = sent |> redirected_to() |> FakeOIDC.approve()
      # Another browser, with no session or with a sign-in of its own under way.
      assert said(get(browser(), "/auth/oidc/callback", params)) =~ "Try again"
      other = get(browser(), "/auth/oidc")
      assert said(other |> recycle() |> get("/auth/oidc/callback", params)) =~ "Try again"

      done = sent |> recycle() |> get("/auth/oidc/callback", params)
      assert person_of(done)
      again = done |> recycle() |> get("/auth/oidc/callback", params)
      assert said(again) =~ "Try again"
      # The code is used up too, for a copy of the browser from before.
      assert said(sent |> recycle() |> get("/auth/oidc/callback", params)) =~ "didn&#39;t work"
    end

    test "after ten minutes, from another provider, stopped by the person, or without a code" do
      old = browser() |> init_test_session(oidc: %{"state" => "s", "nonce" => "n", "verifier" => "v", "at" => System.system_time(:second) - 601})
      assert said(get(old, "/auth/oidc/callback", %{"state" => "s", "code" => "c"})) =~ "took too long"
      assert said(round_trip(browser(), &Map.put(&1, "iss", "https://evil.example.com"))) =~ "didn&#39;t work"
      stopped = round_trip(browser(), &(&1 |> Map.delete("code") |> Map.put("error", "access_denied")))
      refute said(stopped) =~ "wx-error"
      assert said(round_trip(browser(), &Map.delete(&1, "code"))) =~ "didn&#39;t work"
    end

    test "a provider that's down" do
      FakeOIDC.answer(down: true)
      assert said(round_trip()) =~ "Pocket ID isn&#39;t answering"
    end

    test "tries are counted by network" do
      # A network of its own: counts outlive a test, and every other test is on 127.0.0.1.
      network = {10, 77, 0, 1}
      :ok = Wx.Rates.check(:sign_in_link, [network: network], amount: Application.get_env(:wxnderlist, :rates).sign_in_link.network.max)
      assert said(round_trip(%{browser() | remote_ip: network})) =~ "Too many sign-in links opened at once"
    end
  end

  describe "linking" do
    setup do
      FakeOIDC.start!()
      :ok
    end

    test "is for the person who asked, still signed in, and never takes someone else's" do
      ann = person!("Ann")
      ben = person!("Ben")
      round_trip()
      refute ben |> signed_in() |> then(&(Wx.OIDC.linked?(reload(ben)) and &1))

      # Ben links the id that's Ann's.
      linking = ben |> signed_in() |> post("/auth/oidc/link")
      {_, params} = linking |> redirected_to() |> FakeOIDC.approve()
      done = linking |> recycle() |> get("/auth/oidc/callback", params)
      assert Phoenix.Flash.get(done.assigns.flash, :info) =~ "already signs in someone else"
      assert reload(ben).oidc_sub == nil and reload(ann).oidc_sub == "ann-1"

      # Ben started, but Ann is signed in when it comes back.
      FakeOIDC.answer(claims: %{"sub" => "ben-1"})
      linking = ben |> signed_in() |> post("/auth/oidc/link")
      {_, params} = linking |> redirected_to() |> FakeOIDC.approve()
      flow = get_session(linking, :oidc)
      ann |> signed_in() |> put_session(:oidc, flow) |> get("/auth/oidc/callback", params)
      assert reload(ben).oidc_sub == nil and reload(ann).oidc_sub == "ann-1"
      # Signed out, there's nothing to link.
      assert browser() |> post("/auth/oidc/link") |> redirected_to() == "/sign_in"
    end

    test "another site can't start it" do
      ann = person!("Ann")
      conn = ann |> signed_in() |> put_private(:plug_skip_csrf_protection, false)
      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn -> post(conn, "/auth/oidc/link") end
    end

    test "Settings links it, says so, and unlinks it while email codes work" do
      ann = person!("Ann")
      {:ok, view, _} = live(signed_in(ann), "/app/settings/account")
      assert has_element?(view, "#link-oidc button", "Link")
      linking = ann |> signed_in() |> post("/auth/oidc/link")
      {_, params} = linking |> redirected_to() |> FakeOIDC.approve()
      done = linking |> recycle() |> get("/auth/oidc/callback", params)
      {:ok, view, _} = done |> recycle() |> live("/app/settings/account")
      assert has_element?(view, "#settings-said", "Pocket ID is linked.")
      view |> element("#unlink-oidc") |> render_click()
      assert has_element?(view, "#email-note", "Pocket ID is unlinked.")
      assert has_element?(view, "#link-oidc")
      assert reload(ann).oidc_sub == nil

      # The only way in stays.
      round_trip()
      setting(:oidc, Keyword.put(Application.get_env(:wxnderlist, :oidc), :only, true))
      {:ok, view, _} = live(signed_in(ann), "/app/settings/account")
      view |> element("#unlink-oidc") |> render_click()
      assert has_element?(view, "#email-note", "your only way to sign in")
      assert reload(ann).oidc_sub == "ann-1"
    end
  end

  describe "the sign-in page" do
    test "has the button, and the email form unless it's the only way" do
      FakeOIDC.start!()
      html = said(get(browser(), "/sign_in"))
      assert html =~ "Sign in with Pocket ID" and html =~ ~s(name="email")
      assert browser() |> get("/api/sign_in/options") |> json_response(200) |> Map.get("email_codes")
    end

    test "has no email form when the server sends no email" do
      FakeOIDC.start!()
      setting(Wx.Mailer, adapter: Swoosh.Adapters.Logger)
      refute Wx.Mailer.on?()
      html = said(get(browser(), "/sign_in"))
      assert html =~ "Sign in with Pocket ID" and html =~ @ask
      refute html =~ ~s(name="email")
      assert Wx.SignIn.no_email_message() =~ "Sign in on the web with Pocket ID"
    end

    test "with OIDC_ONLY: no codes are emailed, and links and Add a Device's codes still work" do
      FakeOIDC.start!(only: true)
      ann = admin!("Ann")
      html = said(get(browser(), "/sign_in"))
      assert html =~ "Sign in with Pocket ID" and html =~ @ask
      refute html =~ ~s(name="email")
      refute browser() |> get("/api/sign_in/options") |> json_response(200) |> Map.get("email_codes")

      assert %{"sent" => false, "message" => message} = browser() |> post("/api/sign_in", %{email: ann.email}) |> json_response(200)
      assert message =~ "Sign in on the web with Pocket ID"
      refute_receive {:email, _}, 100

      {:ok, link} = Wx.SignIn.link_for(ann.email)
      assert browser() |> post("/sign_in/" <> (link |> String.split("/") |> List.last())) |> redirected_to() =~ "/app"

      Wx.People.put_web_session()
      {:ok, %{code: code}} = Wx.Api.Router.request("POST", "users/#{ann.id}/sign_in_code", %{}, ann)
      assert %{"token" => _} = browser() |> post("/api/sign_in/verify", %{email: ann.email, code: code}) |> json_response(200)
    end
  end

  describe "sign in on your phone or computer" do
    setup do
      FakeOIDC.start!()
      ann = person!("Ann")
      {:ok, ann: ann, conn: round_trip() |> recycle()}
    end

    test "shows a code and link, and goes once another device is signed in", %{ann: ann, conn: conn} do
      {:ok, view, _} = live(conn, "/app")
      assert has_element?(view, "#device-card", "Sign in on your phone or computer")
      view |> element("#device-card-open") |> render_click()
      assert has_element?(view, "#device .wx-qr")
      [_, link] = Regex.run(~r/id="device-link-value"[^>]*value="([^"]+)"/, render(view))
      token = link |> String.split("/") |> List.last()
      assert {:ok, _} = Wx.SignIn.finish_link(token, device: "Ann's iPhone")
      {:ok, view, _} = live(conn, "/app")
      refute has_element?(view, "#device-card")
      assert ann |> Wx.Security.devices() |> Enum.any?(&(&1.name == "Ann's iPhone"))
    end

    test "stays closed, also after signing in again", %{conn: conn} do
      {:ok, view, _} = live(conn, "/app")
      view |> element("#device-card-close") |> render_click()
      refute has_element?(view, "#device-card")
      {:ok, view, _} = round_trip() |> recycle() |> live("/app")
      refute has_element?(view, "#device-card")
      # It's in Settings from then on.
      {:ok, view, _} = live(conn, "/app/settings/account")
      assert has_element?(view, "#devices", "Sign in on your phone or computer")
    end

    test "isn't for someone who signs in another way" do
      {:ok, view, _} = person!("Ben") |> signed_in() |> live("/app")
      refute has_element?(view, "#device-card")
    end
  end

  test "a deleted account frees it: the same person at the provider is new" do
    FakeOIDC.start!(group: "family")
    FakeOIDC.answer(claims: %{"groups" => ["family"]})
    ann = person_of(round_trip())
    :ok = Wx.People.remove(:command_line, ann.id)
    assert person_of(round_trip()).id != ann.id
  end

  test "at another of the server's names, it moves to its own first, once" do
    FakeOIDC.start!()
    moved = get(build_conn(), "/auth/oidc")
    assert redirected_to(moved) == WxWeb.Endpoint.url() <> "/auth/oidc?moved=1"
    assert build_conn() |> get("/auth/oidc?moved=1") |> redirected_to() =~ "/authorize?"
  end

  test "it's off without its settings, and on any server that isn't self-hosted" do
    for path <- ["/auth/oidc", "/auth/oidc/callback"], do: assert(browser() |> get(path) |> response(404))
    FakeOIDC.start!(group: "family")
    Application.put_env(:wxnderlist, :self_hosted, false)
    for path <- ["/auth/oidc", "/auth/oidc/callback"], do: assert(browser() |> get(path) |> response(404))
    refute said(get(browser(), "/sign_in")) =~ "Pocket ID"
    assert Wx.OIDC.children() == []
  end

  test "the settings: what's missing or unsafe is said when the server starts" do
    env = %{"OIDC_ISSUER" => "https://id.example.com", "OIDC_CLIENT_ID" => "wx", "OIDC_CLIENT_SECRET" => "s", "OIDC_ALLOWED_GROUP" => " "}
    assert Wx.OIDC.from_env(%{}) == nil and Wx.OIDC.from_env(%{"OIDC_ISSUER" => " "}) == nil
    assert Wx.OIDC.from_env(env) == [issuer: "https://id.example.com", client_id: "wx", client_secret: "s", name: "OIDC", group: nil, groups_claim: "groups", only: false, trust_email: false]
    assert Wx.OIDC.from_env(Map.merge(env, %{"OIDC_NAME" => "Home", "OIDC_ALLOWED_GROUP" => "family", "OIDC_ONLY" => "on"}))[:only]
    assert Wx.OIDC.from_env(Map.put(env, "OIDC_TRUST_EMAIL", "on"))[:trust_email]
    assert Wx.OIDC.from_env(Map.put(env, "OIDC_GROUPS_CLAIM", " roles "))[:groups_claim] == "roles"
    assert Wx.OIDC.from_env(Map.put(env, "OIDC_GROUPS_CLAIM", ""))[:groups_claim] == "groups"
    assert_raise RuntimeError, ~r/OIDC_CLIENT_SECRET/, fn -> Wx.OIDC.from_env(Map.delete(env, "OIDC_CLIENT_SECRET")) end
    for bad <- ["http://id.example.com", "id.example.com", "https://"], do: assert_raise(RuntimeError, ~r/https/, fn -> Wx.OIDC.from_env(%{env | "OIDC_ISSUER" => bad}) end)
    assert Wx.OIDC.from_env(%{env | "OIDC_ISSUER" => "http://localhost:1411"})
  end
end
