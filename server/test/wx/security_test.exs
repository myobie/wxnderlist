defmodule Wx.SecurityTest do
  use Wx.DataCase, async: true

  import Ecto.Query
  import Swoosh.TestAssertions
  import Wx.SyncHelpers
  alias Wx.{Accounts, McpUrls, Repo, Security, SignIn}
  alias Wx.Api.Router

  defp kinds(user), do: user |> Security.events() |> Enum.map(& &1.kind)

  test "a token unused for 90 days stops working; use keeps it alive" do
    ann = user!("ann")
    token = Accounts.issue_token(ann, "Old Mac")
    assert Accounts.user_for_token(token).id == ann.id

    old = DateTime.add(DateTime.utc_now(), -91 * 86_400)
    Repo.update_all(from(t in Wx.ApiToken, where: t.name == "Old Mac"), set: [last_used_at: old, created_at: old])
    assert Accounts.user_for_token(token) == nil
    refute Enum.any?(Security.devices(ann), &(&1.name == "Old Mac"))

    fresh = Accounts.issue_token(ann, "New Mac")
    Repo.update_all(from(t in Wx.ApiToken, where: t.name == "New Mac"), set: [last_used_at: DateTime.add(DateTime.utc_now(), -2 * 86_400)])
    assert Accounts.user_for_token(fresh).id == ann.id
    # Using it refreshed "last used".
    assert DateTime.diff(DateTime.utc_now(), Repo.get_by!(Wx.ApiToken, name: "New Mac").last_used_at) < 60
  end

  test "devices: listed, revoked from another device (logged), and the revoked token stops working" do
    ann = user!("ann")
    phone = Accounts.issue_token(ann, "Ann's iPhone")
    _mac = Accounts.issue_token(ann, "Ann's Mac")
    {:ok, %{devices: devices}} = Router.call("GET", "devices", %{}, ann)
    iphone = Enum.find(devices, &(&1.name == "Ann's iPhone"))
    assert iphone

    bob = user!("bob")
    assert {:error, 404, _} = Router.call("DELETE", "devices/#{iphone.id}", %{}, bob)
    assert {:ok, %{revoked: true}} = Router.call("DELETE", "devices/#{iphone.id}", %{}, ann)
    assert Accounts.user_for_token(phone) == nil
    assert "device_revoked" in kinds(ann)
  end

  # An event without its own words shows its bare name ("invitation emailed").
  test "everything recorded has its own words" do
    kinds =
      for file <- Path.wildcard("lib/**/*.ex"), [_, kind] <- Regex.scan(~r/Security\.record\([^"\n]*"([a-z_]+)"/, File.read!(file)), uniq: true, do: kind

    assert "invitation_emailed" in kinds
    said = fn kind -> Security.describe(%Security.Event{kind: kind, detail: %{"title" => "Trip", "email" => "ann@example.com", "name" => "Ann Avery"}}) end
    assert Enum.filter(kinds, &(said.(&1) == String.replace(&1, "_", " "))) == []
    assert said.("invitation_emailed") == "Emailed ann@example.com an invitation to “Trip”"
  end

  test "sign-ins are logged; an existing account gets an email about the new device, a new one doesn't" do
    {:ok, %{code: code}} = SignIn.start("pat@example.com")
    {:ok, %{user: pat, new_user: true}} = SignIn.finish("pat@example.com", code, device: "Pat's iPhone")
    assert_email_sent(subject: "Your Wxnderlist code: #{code}")
    refute_email_sent(subject: "New sign-in to Wxnderlist")

    {:ok, %{code: code2}} = SignIn.start("pat@example.com")
    {:ok, %{new_user: false}} = SignIn.finish("pat@example.com", code2, device: "Pat's Mac")
    assert_email_sent(subject: "Your Wxnderlist code: #{code2}")
    assert_email_sent(fn email ->
      assert email.subject == "New sign-in to Wxnderlist"
      assert email.text_body =~ "Pat's Mac"
    end)

    assert Enum.count(kinds(pat), &(&1 == "signed_in")) == 2
    assert [first | _] = Security.events(pat)
    assert Security.describe(first) == "Signed in on Pat's Mac"
  end

  test "agents, calendar and mail URLs, revocations and sign-outs are logged" do
    ann = user!("ann")
    {:ok, %{agent: agent}} = Wx.Agents.create(ann, "Helper")
    {:ok, _} = Wx.Agents.token(ann, agent.id)
    :ok = Wx.Agents.delete(ann, agent.id)
    {:ok, _} = McpUrls.rotate_calendar(ann)
    McpUrls.revoke_calendar(ann)
    {:ok, _} = McpUrls.rotate_mail(ann)
    token = Accounts.issue_token(ann, "CLI")
    Accounts.revoke_token(token)
    for kind <- ~w(agent_created agent_token agent_deleted calendar_url_created calendar_url_revoked mail_url_created signed_out),
        do: assert(kind in kinds(ann), kind)
    {:ok, %{events: events}} = Router.call("GET", "security_events", %{}, ann)
    assert Enum.any?(events, &(&1.text == "Made the agent “Helper”"))
  end

  test "what a device is and when it was last used, in words (fixtures/devices.json, shared with the apps)" do
    spec = Path.expand("../../../fixtures/devices.json", __DIR__) |> File.read!() |> Jason.decode!()
    for [name, kind] <- spec["kinds"], do: assert({name, to_string(Security.kind(name))} == {name, kind})
    today = ~D[2026-12-17]
    for [days, words] <- spec["last_used"], do: assert(Security.last_used(Date.add(today, -days), today) == words)
  end
end
