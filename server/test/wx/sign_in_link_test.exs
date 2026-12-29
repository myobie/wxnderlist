defmodule Wx.SignInLinkTest do
  @moduledoc "Signing in with a link: its page, the app's ticket, the API, and Add a device."
  use WxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions
  import Wx.SyncHelpers
  alias Wx.{Repo, SignIn}

  @vectors Path.expand("../../../fixtures/sign_in_links.json", __DIR__) |> File.read!() |> Jason.decode!()

  @iphone "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
  @mac "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
  @windows "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
  @android "Mozilla/5.0 (Linux; Android 16; Pixel 10) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36"

  defp link!(email) do
    {:ok, url} = SignIn.link_for(email)
    url
  end

  defp token(url), do: url |> String.split("/") |> List.last()
  defp page(url, agent, conn \\ build_conn()), do: conn |> Plug.Conn.put_req_header("user-agent", agent) |> get(URI.parse(url).path)

  # The app button's link, as the app reads it.
  defp ticket(html) do
    [href] = html |> LazyHTML.from_document() |> LazyHTML.query("#open-app") |> LazyHTML.attribute("href")
    %URI{scheme: "wxnderlist", host: "sign-in", query: query} = URI.parse(href)
    %{"server" => "http://localhost:4002", "token" => ticket} = URI.decode_query(query)
    ticket
  end

  defp check(token), do: build_conn() |> post("/api/sign_in/link/check", %{token: token})
  defp exchange(token, device \\ "Ann's iPhone"), do: build_conn() |> post("/api/sign_in/link", %{token: token, device: device})

  test "the app's link is what the apps read (fixtures/sign_in_links.json)" do
    for %{"server" => server, "token" => token, "link" => link} <- @vectors["app"] do
      assert Wx.SignInLink.app(server, token) == link
      assert Wx.SignInLink.app(server <> "/", token) == link
    end
  end

  test "what the apps read about signing in is what the server says (fixtures/sign_in_offer.json)" do
    %{"cases" => cases} = Path.expand("../../../fixtures/sign_in_offer.json", __DIR__) |> File.read!() |> Jason.decode!()
    names = cases |> Enum.flat_map(&Map.keys(&1["options"] || %{})) |> Enum.uniq() |> Enum.sort()
    assert build_conn() |> get("/api/sign_in/options") |> json_response(200) |> Map.keys() |> Enum.sort() == names
  end

  describe "the page" do
    test "on an iPhone, iPad or Mac opens the app first; elsewhere there's only the browser" do
      url = link!("ann@example.com")

      for agent <- [@iphone, @mac] do
        html = url |> page(agent) |> html_response(200)
        assert html =~ "localhost:4002" and html =~ "ann@example.com"
        {app, _} = :binary.match(html, "Open in the Wxnderlist App")
        {browser, _} = :binary.match(html, "Sign In in This Browser")
        assert app < browser
        assert html =~ "https://wxnderlist.app/beta" and html =~ "https://wxnderlist.app/mac"
      end

      for agent <- [@windows, @android] do
        html = url |> page(agent) |> html_response(200)
        refute html =~ "open-app" or html =~ "wxnderlist://"
        assert html =~ "Sign In</button>"
      end
    end

    test "opening it any number of times changes nothing, and it isn't kept or passed on" do
      url = link!("ann@example.com")
      before = Repo.all(SignIn.Request)
      conn = page(url, @iphone)
      page(url, @mac)
      assert Repo.all(SignIn.Request) == before
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
      assert html_response(conn, 200) =~ ~s(name="_csrf_token")
    end

    test "the app's link hasn't the page's own token in it" do
      url = link!("ann@example.com")
      [href] = url |> page(@iphone) |> html_response(200) |> LazyHTML.from_document() |> LazyHTML.query("#open-app") |> LazyHTML.attribute("href")
      refute href =~ token(url)
    end

    test "a browser that's signing in to finish something stays in the browser" do
      url = link!("ann@example.com")

      for key <- [:connect_to, :join_token, :confirm_to] do
        conn = build_conn() |> Plug.Test.init_test_session(%{key => "/x"})
        refute url |> page(@iphone, conn) |> html_response(200) =~ "open-app"
      end
    end
  end

  describe "the app" do
    test "asks whose link it is, then signs in as a new device; then neither the ticket nor the page works" do
      ann = user!("ann")
      url = link!(ann.email)
      ticket = url |> page(@iphone) |> html_response(200) |> ticket()

      # Only the email, as often as it asks.
      for _ <- 1..3, do: assert(ticket |> check() |> json_response(200) == %{"email" => ann.email})
      refute Enum.any?(Wx.Security.devices(ann), &(&1.name == "Ann's iPhone"))

      reply = ticket |> exchange() |> json_response(200)
      assert %{"user_id" => id, "email" => email, "new_account" => false, "new_user" => false} = reply
      assert {id, email} == {ann.id, ann.email}
      assert %Wx.User{id: ^id} = Wx.Accounts.user_for_token(reply["token"])

      # As any new device: in the list, the log and an email.
      assert Enum.any?(Wx.Security.devices(ann), &(&1.name == "Ann's iPhone"))
      assert Enum.any?(Wx.Security.events(ann), &(&1.kind == "signed_in" and &1.detail["device"] == "Ann's iPhone"))
      assert_email_sent(fn email -> email.subject == "New sign-in to Wxnderlist" and email.text_body =~ "Ann's iPhone" end)

      assert %{"error" => "expired", "message" => message} = ticket |> exchange() |> json_response(401)
      assert message =~ "expired or was already used"
      assert ticket |> check() |> json_response(401)
      assert build_conn() |> post(URI.parse(url).path) |> html_response(200) =~ "already used"
    end

    test "signing in in the browser ends the app's ticket too" do
      url = link!("ann@example.com")
      ticket = url |> page(@mac) |> html_response(200) |> ticket()
      assert build_conn() |> post(URI.parse(url).path) |> redirected_to() == "/welcome"
      assert ticket |> exchange() |> json_response(401)
    end

    test "two pages of one link sign in once" do
      url = link!("ann@example.com")
      [one, two] = for _ <- 1..2, do: url |> page(@mac) |> html_response(200) |> ticket()
      assert one |> exchange() |> json_response(200)
      assert two |> exchange() |> json_response(401)
    end

    test "a ticket lasts five minutes, though its link lasts two days" do
      url = link!("ann@example.com")
      %{id: id} = Repo.one!(SignIn.Request)
      at = fn ago -> Phoenix.Token.sign(WxWeb.Endpoint, "sign-in ticket", id, signed_at: System.system_time(:second) - ago) end
      assert at.(290) |> check() |> json_response(200)
      assert at.(310) |> check() |> json_response(401)
      assert at.(310) |> exchange() |> json_response(401)
      assert SignIn.link_live?(token(url))
    end

    test "a ticket can't outlive its link" do
      url = link!("ann@example.com")
      ticket = url |> page(@mac) |> html_response(200) |> ticket()
      Repo.update_all(SignIn.Request, set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])
      assert ticket |> exchange() |> json_response(401)
      assert token(url) |> check() |> json_response(401)
    end

    test "a made-up or changed ticket, or one for something else, is refused" do
      url = link!("ann@example.com")
      %{id: id} = Repo.one!(SignIn.Request)
      ticket = url |> page(@mac) |> html_response(200) |> ticket()

      for bad <- ["", "nope", id, String.slice(ticket, 0..-2//1), Phoenix.Token.sign(WxWeb.Endpoint, "mcp login", id)],
          do: assert(bad |> exchange() |> json_response(401))

      assert build_conn() |> post("/api/sign_in/link", %{}) |> json_response(422)
      assert build_conn() |> post("/api/sign_in/link/check", %{token: %{a: 1}}) |> json_response(422)
      assert SignIn.link_live?(token(url))
    end

    test "`wx login --link` sends the link's own token; a new person gets an account" do
      url = link!("new@example.com")
      assert url |> token() |> check() |> json_response(200) == %{"email" => "new@example.com"}
      assert %{"new_account" => true, "new_user" => true, "name" => _} = url |> token() |> exchange("wx (me)") |> json_response(200)
    end

    test "a self-hosted server where nobody has the address says to ask whoever runs it" do
      link = "new@example.com" |> link!() |> token()
      Application.put_env(:wxnderlist, :self_hosted, true)
      on_exit(fn -> Application.put_env(:wxnderlist, :self_hosted, false) end)
      assert %{"error" => "closed", "message" => "Ask whoever runs this server" <> _} = link |> exchange() |> json_response(403)
      refute Wx.Accounts.get_user_by_email("new@example.com")
    end

    test "asking and signing in are rate limited together, by network" do
      rates = Application.get_env(:wxnderlist, :rates)
      on_exit(fn -> Application.put_env(:wxnderlist, :rates, rates) end)
      Application.put_env(:wxnderlist, :rates, Map.put(rates, :sign_in_link, %{network: %{seconds: 3600, max: 2}}))
      # A network of its own, so no other test's tries count.
      from = fn conn -> %{conn | remote_ip: {198, 51, 100, 77}} end
      good = "ann@example.com" |> link!() |> token()
      assert build_conn() |> from.() |> post("/api/sign_in/link/check", %{token: "guess"}) |> json_response(401)
      assert build_conn() |> from.() |> post("/api/sign_in/link/check", %{token: good}) |> json_response(200)

      for path <- ["/api/sign_in/link/check", "/api/sign_in/link"] do
        assert %{"error" => "rate_limited", "retry_after" => _, "message" => "Too many sign-in links" <> _} =
                 build_conn() |> from.() |> post(path, %{token: good}) |> json_response(429)
      end

      # The web page counts with them: neither opening a link nor its button gets past.
      assert build_conn() |> from.() |> get("/sign_in/#{good}") |> html_response(200) =~ "Too many sign-in links"
      assert build_conn() |> from.() |> post("/sign_in/#{good}") |> html_response(200) =~ "Too many sign-in links"
      assert SignIn.link_live?(good)
    end

    test "no token reaches the log" do
      url = link!("ann@example.com")
      ticket = url |> page(@mac) |> html_response(200) |> ticket()
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          page(url, @iphone)
          check(ticket)
          exchange("not-" <> ticket)
          check(token(url))
          exchange(ticket)
        end)

      assert log =~ "FILTERED"
      refute log =~ ticket or log =~ token(url)
    end
  end

  describe "Add a device (Settings)" do
    setup do
      ann = user!("ann")
      conn = build_conn() |> Plug.Test.init_test_session(%{}) |> put_session(:token, Wx.Accounts.issue_token(ann, "Web"))
      {:ok, view, _} = live(conn, "/app/settings/account")
      %{ann: ann, view: view}
    end

    defp shown(view), do: view |> element("#device-link-value") |> render() |> then(&(Regex.run(~r/value="([^"]+)"/, &1) |> List.last()))

    test "a QR code and a link, made when asked; the code with them is the same request", %{ann: ann, view: view} do
      refute has_element?(view, "#device-link")
      assert Repo.all(SignIn.Request) == []
      view |> element("#add-device") |> render_click()
      url = shown(view)
      assert view |> element(".wx-qr") |> render() =~ "<svg"
      assert Wx.QRCode.svg(url) =~ "<rect"
      refute Wx.QRCode.svg(url) =~ "<?xml"

      [request] = Repo.all(SignIn.Request)
      assert_in_delta DateTime.diff(request.expires_at, DateTime.utc_now(), :minute), 15, 1
      code = view |> element("#device-code-value") |> render() |> then(&(Regex.run(~r/\d{6}/, &1) |> hd()))
      assert {:ok, %{user: %{id: id}}} = SignIn.finish(ann.email, code)
      assert id == ann.id
      refute SignIn.link_live?(token(url))
    end

    test "once the device has signed in, the code goes and the device shows", %{view: view} do
      view |> element("#add-device") |> render_click()
      view |> shown() |> token() |> exchange("Ann's iPad") |> json_response(200)
      html = render(view)
      assert html =~ "Ann&#39;s iPad"
      refute has_element?(view, "#device-link")
    end

    test "it goes when it has expired; an older one's end doesn't take the newer one", %{view: view} do
      view |> element("#add-device") |> render_click()
      old = shown(view)
      view |> element("#add-device") |> render_click()
      new = shown(view)
      assert new != old
      # The page passes it on to the pane with a message of its own: drawn once, that one has been sent.
      send(view.pid, {:device_expired, old})
      render(view)
      assert shown(view) == new
      send(view.pid, {:device_expired, new})
      render(view)
      refute render(view) =~ "device-link-value"
    end

    test "no more than five an hour", %{view: view} do
      for _ <- 1..6, do: view |> element("#add-device") |> render_click()
      assert view |> element("#add-device-problem") |> render() =~ "Too many codes"
      refute has_element?(view, "#device-link")
    end
  end
end
