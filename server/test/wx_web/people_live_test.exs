defmodule WxWeb.PeopleLiveTest do
  use WxWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Wx.{SelfHostedHelpers, SyncHelpers}
  alias Wx.{People, Repo}

  @people "/app/settings/people"

  setup do
    self_host()
    ann = admin!("Ann")
    %{ann: ann, ben: person!("Ben"), conn: signed_in(ann)}
  end

  defp signed_in(user), do: build_conn() |> Plug.Test.init_test_session(%{token: Wx.Accounts.issue_token(user, "Web")})
  defp page(conn, path \\ ""), do: live(conn, @people <> path) |> then(fn {:ok, view, _} -> view end)
  defp link_shown(view), do: view |> element("#person-link-value") |> render() |> then(&Regex.run(~r/value="([^"]+)"/, &1)) |> List.last()

  describe "who gets in" do
    test "an admin, from Settings; a member finds no page and no link to it; signed out, sign in first", %{conn: conn, ben: ben} do
      {:ok, settings, _} = live(conn, "/app/settings")
      assert settings |> element("#nav-people") |> render_click() |> elem(1) |> elem(1) |> Map.get(:to) == @people
      assert page(conn) |> has_element?("#people-total", "2 people")

      for path <- ["", "/new", "/server", "/#{ben.id}"] do
        assert signed_in(ben) |> get(@people <> path) |> html_response(404) == "Not Found"
        assert build_conn() |> get(@people <> path) |> redirected_to() == "/sign_in"
      end

      {:ok, settings, _} = live(signed_in(ben), "/app/settings")
      refute has_element?(settings, "#nav-people") or has_element?(settings, "#nav-server")
    end

    test "an open page stops working the moment its person isn't an admin, is signed out, or the server isn't self-hosted", %{conn: conn, ann: ann, ben: ben} do
      cleo = admin!("Cleo")

      stops = [
        fn -> Repo.update_all(Wx.User, set: [server_admin: false]) end,
        fn -> Repo.delete_all(Wx.ApiToken) end,
        fn -> Application.put_env(:wxnderlist, :self_hosted, false) end
      ]

      # Nothing told the page: the event itself looks.
      for stop <- stops do
        view = page(conn, "/#{ben.id}")
        render_click(pane(view), "ask", %{"what" => "admin"})
        stop.()
        assert {:error, {:redirect, %{to: "/app/settings"}}} = render_click(pane(view), "confirm", %{})
        refute reload(ben).server_admin
        # As it was, for the next.
        Application.put_env(:wxnderlist, :self_hosted, true)
        for a <- [ann, cleo], do: Repo.update!(Ecto.Changeset.change(reload(a), server_admin: true))
        token = Plug.Conn.get_session(conn, :token)
        unless Wx.Accounts.user_for_token(token), do: Repo.insert!(%Wx.ApiToken{id: Wx.UUIDv7.generate(), user_id: ann.id, token_hash: Wx.Accounts.hash_token(token), name: "Web"})
      end

      # Told: it goes away by itself.
      view = page(conn)
      :ok = People.set_admin(:command_line, ann.id, false)
      assert_redirect(view, "/app/settings")
    end
  end

  test "adding: the form, what's wrong with it, then the person with a link that signs them in", %{conn: conn} do
    view = page(conn, "/new?email=cat%40example.com")
    assert view |> element("#add-email") |> render() =~ "cat@example.com"

    html = view |> form("#add-person", %{"email" => "ben@example.com", "name" => "Benny"}) |> render_submit()
    assert html =~ "ben@example.com is already on this server." and html =~ "Benny"

    view |> form("#add-person", %{"email" => "cat@example.com", "name" => "Cat Cole"}) |> render_submit()
    cat = Wx.Accounts.get_user_by_email("cat@example.com")
    assert_patch(view, "#{@people}/#{cat.id}")
    assert has_element?(view, "#person-done", "Cat Cole is on this server now.")
    assert has_element?(view, "#person-facts", "Member")
    token = view |> link_shown() |> String.split("/") |> List.last()
    assert {:ok, %{user: %{id: id}}} = Wx.SignIn.finish_link(token)
    assert id == cat.id

    # Someone else, and back: the link isn't shown again.
    ben = Wx.Accounts.get_user_by_email("ben@example.com")
    for id <- [ben.id, cat.id] do
      view |> element("#back-to-section") |> render_click()
      view |> element("#person-#{id}") |> render_click()
    end
    refute has_element?(view, "#person-link")
    refute has_element?(view, "#person-done")
  end

  test "admin and member: asked first, cancelled, then done; the last admin is told why not", %{conn: conn, ann: ann, ben: ben} do
    view = page(conn, "/#{ben.id}")
    view |> element("#make-admin") |> render_click()
    assert view |> element("#confirm-admin") |> render() =~ "add and remove people"
    view |> element("#confirm-admin button", "Cancel") |> render_click()
    refute has_element?(view, "#confirm-admin")
    # A confirmation nobody asked for does nothing.
    render_click(pane(view), "confirm", %{})
    refute reload(ben).server_admin

    me = page(conn, "/#{ann.id}")
    refute has_element?(me, "#sign-out") or has_element?(me, "#remove")
    me |> element("#make-member") |> render_click()
    me |> element("#confirm-member button", "Make Member") |> render_click()
    assert has_element?(me, "#person-error", "Make someone else an admin first.")

    view |> element("#make-admin") |> render_click()
    view |> element("#confirm-admin button", "Make Admin") |> render_click()
    assert reload(ben).server_admin
    assert has_element?(view, "#person-done", "Ben is an admin now.")
    assert has_element?(view, "#make-member")
  end

  test "signing out everywhere, and a new link", %{conn: conn, ben: ben} do
    token = Wx.Accounts.issue_token(ben, "iPhone")
    view = page(conn, "/#{ben.id}")
    view |> element("#make-link") |> render_click()
    first = link_shown(view)
    view |> element("#sign-out") |> render_click()
    view |> element("#confirm-sign-out button", "Sign Out") |> render_click()
    assert Wx.Accounts.user_for_token(token) == nil
    # The link it showed stopped working too, so it isn't shown.
    refute has_element?(view, "#person-link")
    refute first |> String.split("/") |> List.last() |> Wx.SignIn.link_live?()
    view |> element("#make-link") |> render_click()
    assert link_shown(view) != first
  end

  test "removing takes typing their address", %{conn: conn, ben: ben} do
    view = page(conn, "/#{ben.id}")
    html = view |> element("#remove") |> render_click()
    assert html =~ "A list they share goes to whoever has been on it longest."
    view |> form("#confirm-remove", %{"typed" => "ann@example.com"}) |> render_submit()
    assert has_element?(view, "#person-error", "Nobody was removed.")
    assert reload(ben).deleted_at == nil
    view |> form("#confirm-remove", %{"typed" => " Ben@example.com "}) |> render_submit()
    assert_patch(view, @people)
    assert reload(ben).deleted_at
    assert has_element?(view, "#people-total", "1 person")
    assert page(conn, "/#{ben.id}") |> has_element?("#person-gone")
  end

  test "an admin can't remove or sign out themselves here, whatever the browser sends", %{conn: conn, ann: ann} do
    admin!("Cleo")
    view = page(conn, "/#{ann.id}")
    for {what, params} <- [{"sign_out", %{}}, {"remove", %{"typed" => "ann@example.com"}}] do
      render_click(pane(view), "ask", %{"what" => what})
      render_click(pane(view), "confirm", params)
      assert has_element?(view, "#person-error", "That's you.")
    end
    assert reload(ann).deleted_at == nil
  end

  test "searching and pages are in the address; nothing of anyone's lists is on the page", %{conn: conn, ben: ben} do
    list = list!(ben, "Secret plans")
    task!(ben, list, "Buy a volcano")
    for n <- 10..60, do: {:ok, _} = Wx.Accounts.create_user(%{"email" => "p#{n}@example.com", "name" => "Person #{n}"}, by: :admin)

    view = page(conn)
    assert has_element?(view, "#people-pages", "Page 1 of 2")
    view |> element("#people-after") |> render_click()
    assert_patch(view, @people <> "?page=2")
    view |> form("#people-search", %{"q" => "ben@"}) |> render_change()
    assert_patch(view, @people <> "?q=ben%40")
    assert has_element?(view, "#people-total", "1 found")
    view |> element("#person-#{ben.id}") |> render_click()
    assert_patch(view, "#{@people}/#{ben.id}?q=ben%40")
    # Behind it are the admin's own lists.
    refute render(view) =~ "Secret plans"
    html = view |> element("#settings") |> render()
    for private <- ["Secret plans", "volcano", "Welcome to Wxnderlist"], do: refute(html =~ private)
  end

  test "the page after changes made elsewhere is the page a fresh load draws", %{conn: conn, ben: ben} do
    cleo = admin!("Cleo")
    paths = ["", "/new", "/#{ben.id}", "/#{cleo.id}"]
    open = for path <- paths, do: {path, page(conn, path)}

    {:ok, _} = People.add(:command_line, "dora@example.com", "Dora")
    :ok = People.set_admin(:command_line, ben.id, true)
    :ok = People.remove(:command_line, cleo.id)
    {:ok, _} = Wx.Accounts.update_profile(reload(ben), ben.id, %{"revision" => reload(ben).revision, "name" => "Benjamin"})
    Wx.Security.signed_in(ben, "iPhone", "email", true)
    Wx.Accounts.issue_token(ben, "iPhone")
    # The database grows by itself, and its size is looked up once, when the page opens.
    Wx.Repo.query!("CREATE TABLE growth AS SELECT repeat('x', 1000) AS x FROM generate_series(1, 3000)")
    People.changed()
    render_async(open |> hd() |> elem(1))

    for {path, view} <- open do
      fresh = page(conn, path)
      if path == "", do: render_async(fresh)
      assert without_size(view) == without_size(fresh)
    end
  end

  defp without_size(view), do: view |> render() |> WxWeb.StateOracle.normalize() |> String.replace(~r/(Postgres [\d.]+), [\d.]+ [KMG]B/, "\\1")

  test "this server: what's on, with no setting's value; a test email goes to the admin", %{conn: conn} do
    setting(:apns, key: "SECRET-KEY", key_id: "SECRET-ID", team_id: "T", topic: "t")
    view = page(conn, "/server")
    html = render_async(view)
    assert has_element?(view, "#server-database", "Working · Postgres")
    assert has_element?(view, "#server-storage", "Working")
    assert has_element?(view, "#server-email", "On")
    assert has_element?(view, "#server-push", "Not set up")
    refute html =~ "SECRET"
    refute has_element?(view, "#test-push")
    view |> element("#test-email") |> render_click()
    render_async(view)
    assert_receive {:email, %{to: [{_, "ann@example.com"}], subject: "Wxnderlist test email"}}
    assert has_element?(view, "#tested", "ann@example.com")
  end

  test "this server: the sign-in provider, when there is one, and whether it answers", %{conn: conn} do
    view = page(conn, "/server")
    render_async(view)
    refute has_element?(view, "#server-oidc")
    Wx.FakeOIDC.start!()
    view = page(conn, "/server")
    html = render_async(view)
    assert has_element?(view, "#server-oidc", "Working")
    assert html =~ "Sign-in with Pocket ID"
    refute html =~ "shhh"
    stop_supervised!(Wx.OIDC.Provider)
    view = page(conn, "/server")
    render_async(view)
    assert has_element?(view, "#server-oidc", "Not answering")
  end

  test "a new admin sees who to add first, and nothing in red", %{conn: conn, ben: ben} do
    :ok = People.remove(:command_line, ben.id)
    view = page(conn, "")
    render_async(view)
    assert has_element?(view, "#people-welcome", "Add the people who'll use this server") 
    for id <- ~w(#server-facts #backup-warning #nav-server-note .wx-error), do: refute(has_element?(view, id))
    view |> element("#nav-add") |> render_click()
    assert has_element?(view, "#add-person")
  end

  test "the last backup: a hint on a new server, a warning when there's none after a week, or it's old", %{conn: conn} do
    look = fn -> conn |> page("/server") |> tap(&render_async/1) end
    view = look.()
    assert has_element?(view, "#server-backup", "None yet") and has_element?(view, "#backup-hint", "bin/self-host backup --nightly")
    refute has_element?(view, "#backup-warning") or has_element?(view, "#nav-server-note")

    Repo.update_all(Wx.User, set: [created_at: DateTime.add(DateTime.utc_now(), -8, :day)])
    view = look.()
    assert has_element?(view, "#backup-warning", "This server has no backup.") and has_element?(view, "#nav-server-note", "No backup yet")
    refute has_element?(view, "#backup-hint")
    # The list says it too: the first page is about people, and shows no server facts.
    list = page(conn, "")
    render_async(list)
    assert has_element?(list, "#nav-server-note") and not has_element?(list, "#backup-warning")

    Wx.LastBackup.made(12_000_000)
    view = look.()
    assert has_element?(view, "#server-backup", "UTC, 12 MB")
    refute has_element?(view, "#backup-warning")

    Repo.update_all(Wx.LastBackup, set: [made_at: ~U[2026-11-30 04:05:00.000000Z]])
    view = look.()
    assert has_element?(view, "#server-backup", "Nov 30, 04:05 UTC") and has_element?(view, "#backup-warning", "more than a week old")
  end

  test "a test notification goes to the admin's own devices, and says what Apple refused", %{conn: conn, ann: ann, ben: ben} do
    Wx.Push.Fake.on()
    on_exit(&Wx.Push.Fake.off/0)
    view = page(conn, "/server")
    render_async(view)
    view |> element("#test-push") |> render_click()
    assert render_async(view) =~ "ann@example.com has no devices that take notifications."

    for {user, token} <- [{ann, "aa11"}, {ann, "dead22"}, {ben, "bb33"}] do
      now = DateTime.utc_now()
      Repo.insert!(%Wx.PushDevice{id: Wx.UUIDv7.generate(), user_id: user.id, api_token_id: Wx.Push.api_token_id(Wx.Accounts.hash_token(Wx.Accounts.issue_token(user, "iPhone"))), token: token, platform: "ios", environment: "production", bundle_id: "com.example.wx", last_seen_at: now, created_at: now, updated_at: now})
    end

    view |> element("#test-push") |> render_click()
    html = render_async(view)
    assert html =~ "1 of 2 devices got it." and html =~ "BadDeviceToken"
    assert_received {:push, %{token: "aa11"}, _}
    assert_received {:push, %{token: "dead22"}, _}
    refute_received {:push, _, _}
  end

  test "inviting someone who isn't here: an admin gets a way to add them, a member is told to ask", %{conn: conn, ann: ann, ben: ben} do
    for {user, conn} <- [{ann, conn}, {ben, signed_in(ben)}] do
      list = list!(user)
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
      render_click(view, "open_sharing", %{"id" => list.id})
      render_click(view, "open_invite", %{"kind" => "list"})
      render_submit(view, "invite_people", %{"emails" => "dora@example.com", "role" => "editor"})
      html = render(view)
      assert html =~ "on this server yet."
      assert html =~ "Ask an admin" == (user.id == ben.id)
      assert html =~ "/app/settings/people/new?email=dora%40example.com" == (user.id == ann.id)
    end
  end
end
