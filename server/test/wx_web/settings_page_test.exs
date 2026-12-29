defmodule WxWeb.SettingsPageTest do
  @moduledoc "Settings' sections: which there are, where each one is, and the addresses from before there were sections."
  # Not async: the tip jar is read from the environment.
  use WxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  import Wx.SelfHostedHelpers
  alias WxWeb.SettingsPage

  defp sign_in(user), do: build_conn() |> Plug.Test.init_test_session(%{token: Wx.Accounts.issue_token(user, "Web")})
  defp names(nav), do: for({_, sections} <- nav, s <- sections, do: s.name)

  defp tip_jar do
    System.put_env(%{"TIP_JAR" => "on", "TIP_JAR_STRIPE_COFFEE" => "https://buy.stripe.com/test_coffee"})
    on_exit(fn -> for key <- ~w(TIP_JAR TIP_JAR_STRIPE_COFFEE), do: System.delete_env(key) end)
  end

  test "the sections: Support Us where there are tips (else Other Devices), people and the server only for an admin of a self-hosted server" do
    everyone = ["General", "Smart lists", "Appearance", "Notifications", "Agents", "Account"]
    others = ["Other Devices"]
    assert names(SettingsPage.nav(user!("ann"))) == everyone ++ others
    self_host()
    assert names(SettingsPage.nav(person!("Ben"))) == everyone ++ others
    assert names(SettingsPage.nav(admin!("Ann"))) == everyone ++ others ++ ["People", "This Server"]
    tip_jar()
    assert names(SettingsPage.nav(person!("Cat"))) == everyone ++ ["Support Us"]
  end

  test "every section opens from the list, is marked there, and has its own title" do
    self_host()
    tip_jar()
    ann = admin!("Ann")

    for {_, sections} <- SettingsPage.nav(ann), s <- sections do
      {:ok, view, html} = live(sign_in(ann), s.path)
      assert html =~ ~s(data-screen="detail")
      assert view |> element("#nav-#{s.key}[aria-current=page]") |> render() =~ ~s(href="#{s.path}")
      assert has_element?(view, "#section-#{s.key} > header h2", s.name)
      assert page_title(view) == s.name <> " · Settings"
      # One main action in a section.
      refute html |> LazyHTML.from_document() |> LazyHTML.query(".wx-section .wx-primary") |> Enum.count() > 1, "#{s.name} has more than one main action"
    end
  end

  test "the address without a section is the list of them, with General beside it" do
    {:ok, view, html} = live(sign_in(user!("ann")), "/app/settings")
    assert html =~ ~s(data-screen="list")
    assert has_element?(view, "#nav-general[aria-current=page]") and has_element?(view, "#set-new_todo_position")
  end

  test "deleting an account with no email asks once; one with an email gets a code" do
    {:ok, %{user: guest}} = Wx.Guests.create({10, 1, 2, 3}, device: "Web")
    {:ok, view, _} = live(sign_in(guest), "/app/settings/account")
    view |> element("#ask-delete") |> render_click()
    refute has_element?(view, "#send-delete-code")
    refute render(view) =~ "We email you a code"
    view |> element("#delete-guest") |> render_click()
    assert_redirect(view, "/sign_in")
    refute Wx.Repo.get!(Wx.User, guest.id).email == guest.email

    ann = user!("ann")
    {:ok, view, _} = live(sign_in(ann), "/app/settings/account")
    view |> element("#ask-delete") |> render_click()
    refute has_element?(view, "#delete-guest")
    # Asked for anyway, it deletes nobody with an email.
    render_click(element(view, "#send-delete-code"))
    assert has_element?(view, "#delete-account")
    view |> with_target("#settings-pane") |> render_click("delete_guest", %{})
    assert Wx.Repo.get!(Wx.User, ann.id).email == ann.email
  end

  test "a dialog over the list that was open, which is there as it was when it closes" do
    ann = user!("ann")
    list = list!(ann, "Trip planning")
    task = task!(ann, list, "Book the train")
    there = "/app/lists/#{list.id}?task=#{task.id}"
    {:ok, view, _} = live(sign_in(ann), there)
    render_click(view, "toggle_completed_list", %{})
    before = view |> element("#wx-app") |> render()

    view |> element("a[title=Settings]") |> render_click()
    assert_patch(view, "/app/settings")
    view |> element("#nav-account") |> render_click()
    assert has_element?(view, "dialog#settings #section-account") and has_element?(view, ".wx-header h1", "Trip planning")
    assert has_element?(view, "#settings-who", "ann") and page_title(view) == "Account · Settings"

    view |> element("#close-settings") |> render_click()
    assert_patch(view, there)
    refute has_element?(view, "#settings")
    assert view |> element("#wx-app") |> render() == before
    assert page_title(view) == "Wxnderlist"
  end

  test "opened by its address, it closes onto the lists" do
    {:ok, view, _} = live(sign_in(user!("ann")), "/app/settings/lists")
    assert has_element?(view, "#sidebar")
    view |> element("#close-settings") |> render_click()
    assert_patch(view, "/app")
  end

  test "the address of a section that moved opens the one it's in now" do
    ann = user!("ann")

    for {path, section} <- SettingsPage.moved() do
      {:error, {:live_redirect, %{to: to}}} = live(sign_in(ann), path)
      assert to == SettingsPage.path(section)
    end
  end

  test "every smart list is in Lists, in the sidebar's order, with the sidebar's icon" do
    {:ok, _, html} = live(sign_in(user!("ann")), "/app/settings/lists")
    page = LazyHTML.from_document(html)
    assert page |> LazyHTML.query("#smart-lists label") |> Enum.map(&LazyHTML.text/1) == ["Assigned to me", "Starred", "Today", "Tomorrow", "Agents", "All", "Completed", "Trash"]
    assert page |> LazyHTML.query("#smart-lists .wx-nav-icon") |> LazyHTML.attribute("class") == for(k <- ~w(assigned starred today tomorrow agents all completed), do: WxWeb.AppLive.smart_icon(k) <> " wx-nav-icon") ++ ["icon-trash wx-nav-icon"]
  end

  test "coming back from Stripe: the old address opens Support Us, which says thank you" do
    conn = sign_in(user!("ann"))
    assert {:ok, _, _} = live(conn, "/app/settings?thanks=1")
    # Without tips it's about your other devices only.
    {:ok, view, _} = live(conn, "/app/settings/support?thanks=1")
    refute has_element?(view, "#tip-jar")
    assert has_element?(view, "#section-support > header h2", "Other Devices")
    tip_jar()
    assert {:error, {:live_redirect, %{to: "/app/settings/support?thanks=1"}}} = live(conn, "/app/settings?thanks=1")
    {:ok, view, _} = live(conn, "/app/settings/support?thanks=1")
    assert has_element?(view, "#tip-jar [role=status]", "Thank you!")
    assert has_element?(view, "#tip-coffee[href='https://buy.stripe.com/test_coffee']", "$3")
  end

  test "turned on without any Stripe link, there are no tips to see" do
    tip_jar()
    System.delete_env("TIP_JAR_STRIPE_COFFEE")
    ann = user!("ann")
    assert "Other Devices" in names(SettingsPage.nav(ann))
    {:ok, view, html} = live(sign_in(ann), "/app/settings/support?thanks=1")
    refute has_element?(view, "#tip-jar")
    refute html =~ "Support Us" or html =~ "Stripe" or html =~ "Thank you!"
  end

  test "Other Devices: every place to get it, and how a guest gets to their lists there" do
    {:ok, view, _} = live(sign_in(user!("ann")), "/app/settings/support")
    for d <- Wx.OtherDevices.all(), do: assert(has_element?(view, "#device-#{d["id"]} a[href='#{d["url"]}']"))
    assert has_element?(view, "#device-iphone .wx-qr svg")
    assert has_element?(view, "#other-devices-sign-in", "with the same email")
    for p <- Wx.OtherDevices.makers()["people"], do: assert(has_element?(view, "#makers a[href='#{p["url"]}']", p["name"]))

    {:ok, %{user: guest}} = Wx.Guests.create({10, 1, 2, 4}, device: "Web")
    {:ok, view, _} = live(sign_in(guest), "/app/settings/support")
    assert has_element?(view, "#other-devices-sign-in", "Add your email")
  end

  test "what a section showed once goes when you leave it" do
    {:ok, view, _} = live(sign_in(user!("ann")), "/app/settings/account")
    view |> element("#add-device") |> render_click()
    assert has_element?(view, "#device-link")
    view |> element("#nav-notifications") |> render_click()
    view |> element("#calendar-make") |> render_click()
    assert has_element?(view, "#calendar-url")
    view |> element("#nav-account") |> render_click()
    refute has_element?(view, "#device-link")
    view |> element("#nav-notifications") |> render_click()
    refute has_element?(view, "#calendar-url")
    assert has_element?(view, "#calendar-on")
  end

  test "every control has a name" do
    ann = user!("ann")

    for {_section, path} <- SettingsPage.routes() do
      {:ok, _, html} = live(sign_in(ann), path)
      page = LazyHTML.from_document(html)
      labelled = page |> LazyHTML.query("label[for]") |> LazyHTML.attribute("for")

      for control <- LazyHTML.query(page, ".wx-section :is(input:not([type=hidden]), select)") do
        [id | _] = LazyHTML.attribute(control, "id") ++ [nil]
        in_label = path =~ "account" and LazyHTML.attribute(control, "type") == ["file"]
        assert id in labelled or LazyHTML.attribute(control, "aria-label") != [] or in_label, "no name in #{path}: #{LazyHTML.to_html(control)}"
      end
    end
  end
end
