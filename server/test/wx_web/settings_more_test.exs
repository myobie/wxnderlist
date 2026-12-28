defmodule WxWeb.SettingsMoreTest do
  use WxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers

  defp sign_in(conn, user) do
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, Wx.Accounts.issue_token(user, "Web"))
  end

  test "duplicate a list from its header", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    task!(ann, list, "passport")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
    render_click(view, "duplicate_list", %{})
    copy = Wx.Repo.get_by!(Wx.List, title: "Trip (copy)")
    assert_patch(view, "/app/lists/#{copy.id}")
    assert render(view) =~ "passport"
  end

  test "choosing a theme keeps the font: the theme's own until then, a chosen one as it is", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/appearance")
    setting = fn key -> Wx.Repo.get_by(Wx.Setting, user_id: ann.id, key: key) |> then(&(&1 && &1.value)) end
    # Rosé Pine's font is serif; the font shown (Classic's, rounded) stays.
    render_change(pane(view), "set", %{"key" => "theme", "value" => "Rosé Pine"})
    assert {setting.("theme"), setting.("font")} == {"Rosé Pine", "rounded"}
    render_change(pane(view), "set", %{"key" => "font", "value" => "mono"})
    render_change(pane(view), "set", %{"key" => "theme", "value" => "Notes"})
    assert {setting.("theme"), setting.("font")} == {"Notes", "mono"}
  end

  test "themes: one group of radio buttons, the chosen one ticked; choosing plays its sound only when sounds are on", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/appearance")
    assert has_element?(view, ~s([role=radiogroup][aria-labelledby=theme-label] input[value=Classic][checked]))
    view |> form("#set-theme", %{"value" => "Mint"}) |> render_change()
    assert has_element?(view, ~s(#set-theme input[value=Mint][checked])) and not has_element?(view, ~s(#set-theme input[value=Classic][checked]))
    assert_push_event(view, "theme-sound", %{sound: "pop"})
    render_change(pane(view), "set", %{"key" => "sounds", "value" => "false"})
    view |> form("#set-theme", %{"value" => "Ayu"}) |> render_change()
    refute_push_event(view, "theme-sound", %{})
  end

  test "calendar: make a URL that works, then turn it off", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/notifications")
    html = render_click(pane(view), "calendar_url", %{})
    [url] = Regex.run(~r{http://[^"]+/calendar/[^"]+\.ics}, html)
    assert html =~ "webcal://"
    assert response(get(build_conn(), URI.parse(url).path), 200) =~ "BEGIN:VCALENDAR"
    render_click(pane(view), "calendar_off", %{})
    assert response(get(build_conn(), URI.parse(url).path), 404)
  end

  test "import a Wunderlist backup by uploading it", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/account")
    render_change(pane(view), "validate_import", %{"source" => "wunderlist"})
    backup = File.read!(Path.expand("../../../fixtures/wunderlist_backup.json", __DIR__))
    file = file_input(view, "form[phx-submit=import]", :wunderlist, [%{name: "wunderlist.json", content: backup, type: "application/json"}])
    render_upload(file, "wunderlist.json")
    assert render_submit(pane(view), "import", %{"source" => "wunderlist"}) =~ "Imported 1 list and 5 to-dos."
    assert Wx.Repo.get_by!(Wx.List, created_by_id: ann.id, title: "Groceries")
  end

  test "restore a Wxnderlist backup from another account (moving servers)", %{conn: conn} do
    bob = user!("bob")
    task!(bob, list!(bob, "Trip"), "Book the train")
    {:ok, path, []} = Wx.Backup.export(bob)
    backup = File.read!(path)
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/account")
    assert has_element?(view, ~s(a[href="/export.wxbackup"]), "Download")
    render_change(pane(view), "validate_import", %{"source" => "wxnderlist"})
    file = file_input(view, "form[phx-submit=import]", :wunderlist, [%{name: "bob.wxbackup", content: backup, type: "application/vnd.wxnderlist.backup+zip"}])
    render_upload(file, "bob.wxbackup")
    assert render_submit(pane(view), "import", %{"source" => "wxnderlist"}) =~ "Restored 1 lists, 1 to-dos"
    trip = Wx.Repo.get_by!(Wx.List, created_by_id: ann.id, title: "Trip")
    assert Wx.Repo.get_by!(Wx.Task, list_id: trip.id, title: "Book the train")
  end

  test "import several Todoist project files at once", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/account")
    render_change(pane(view), "validate_import", %{"source" => "todoist"})
    csv = File.read!(Path.expand("../../../fixtures/imports/Home_Projects.csv", __DIR__))
    file = file_input(view, "form[phx-submit=import]", :wunderlist, [%{name: "Garden.csv", content: csv, type: "text/csv"}])
    render_upload(file, "Garden.csv")
    assert render_submit(pane(view), "import", %{"source" => "todoist"}) =~ "Imported 1 list and 2 to-dos."
    assert Wx.Repo.get_by!(Wx.List, created_by_id: ann.id, title: "Garden")
  end

  test "an import that's too big to read into memory isn't read", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/account")
    render_change(pane(view), "validate_import", %{"source" => "todoist"})
    csv = "TYPE,CONTENT\n" <> String.duplicate("task,Buy milk\n", 3_700_000)
    file = file_input(view, "form[phx-submit=import]", :wunderlist, [%{name: "Garden.csv", content: csv, type: "text/csv"}])
    render_upload(file, "Garden.csv")
    assert render_submit(pane(view), "import", %{"source" => "todoist"}) =~ "Imports can be up to 50 MB."
    refute Wx.Repo.get_by(Wx.List, created_by_id: ann.id, title: "Garden")
  end

  test "security: devices with sign out, recent activity", %{conn: conn} do
    ann = user!("ann")
    _phone = Wx.Accounts.issue_token(ann, "Work iPhone")
    conn = sign_in(conn, ann)
    {:ok, view, _} = live(conn, "/app/settings/account")
    phone = Enum.find(Wx.Security.devices(ann), &(&1.name == "Work iPhone"))
    assert has_element?(view, "#device-#{phone.id}", "Work iPhone")
    # The one in use comes first, and says so.
    here = Wx.Security.device_id(Plug.Conn.get_session(conn, :token))
    assert has_element?(view, "#devices .wx-heading + #device-#{here}", "This browser")
    refute has_element?(view, "#device-#{phone.id}", "This browser")
    render_click(pane(view), "revoke_device", %{"id" => phone.id})
    refute has_element?(view, "#device-#{phone.id}")

    assert render(view) =~ "Signed out Work iPhone from another device"
  end

  test "your name is saved on leaving the field; emptied, the name comes back", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/account")
    view |> element("#profile-name") |> render_blur(%{"value" => "Ann Avery"})
    assert Wx.Repo.get!(Wx.User, ann.id).name == "Ann Avery"
    page = view |> element("#section-account .wx-section-body") |> render() |> then(&Regex.run(~r/id="(settings-\d+)"/, &1))
    view |> element("#profile-name") |> render_blur(%{"value" => " "})
    assert Wx.Repo.get!(Wx.User, ann.id).name == "Ann Avery"
    assert has_element?(view, ~s(#profile-name[value="Ann Avery"]))
    # Drawn again: the browser keeps what's typed in a field that didn't change.
    refute view |> element("#section-account .wx-section-body") |> render() |> then(&Regex.run(~r/id="(settings-\d+)"/, &1)) == page
  end

  test "emails: add one by its link, then remove the first (the other becomes main)", %{conn: conn} do
    ann = user!("ann")
    conn = sign_in(conn, ann)
    {:ok, view, html} = live(conn, "/app/settings/account")
    assert html =~ "Emails" and html =~ ann.email
    html = render_submit(pane(view), "add_email", %{"email" => "nope"})
    assert html =~ "look like an email address"
    html = render_submit(pane(view), "add_email", %{"email" => "ann@work.example"})
    assert html =~ "We sent a link to ann@work.example"
    [link] = Regex.run(~r{/account/emails/[^"]+}, html)
    # The link's page asks (signed in as this account); its button adds it.
    assert get(conn, link) |> html_response(200) =~ "Add ann@work.example"
    assert redirected_to(post(conn, link)) == "/app/settings/account"

    {:ok, view, html} = live(conn, "/app/settings/account")
    assert html =~ "ann@work.example"
    html = render_click(pane(view), "remove_email", %{"email" => ann.email})
    assert html =~ "is off your account"
    assert Wx.Repo.get!(Wx.User, ann.id).email == "ann@work.example"
    refute html =~ ~s(phx-value-email="ann@work.example")
  end

  test "an Apple ID can be unlinked in Settings", %{conn: conn} do
    ann = user!("ann") |> Ecto.Changeset.change(apple_sub: "ann-apple") |> Wx.Repo.update!()
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/account")
    html = view |> element("#unlink-apple") |> render_click()
    assert html =~ "Your Apple ID is unlinked."
    refute has_element?(view, "#apple-id")
    assert Wx.Repo.get!(Wx.User, ann.id).apple_sub == nil
    assert render(view) =~ "Unlinked the Apple ID"
  end
end
