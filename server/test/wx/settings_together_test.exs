defmodule Wx.SettingsTogetherTest do
  @moduledoc """
  PUT settings with a list writes several settings in one write: all of them, or none.
  Choosing a theme writes the theme and the font kept on screen together, so a refused
  theme leaves the font as it was.
  """
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.{Repo, Web}
  alias Wx.Api.Router

  defp setting(user, key, value) do
    {:ok, %{"object" => %{"id" => id}}} = Router.call("POST", "settings", %{"id" => Web.new_id(), "key" => key, "value" => value}, user) |> json()
    Repo.get!(Wx.Setting, id)
  end

  defp json({:ok, body}), do: {:ok, body |> Jason.encode!() |> Jason.decode!()}
  defp json(other), do: other

  defp stored(user), do: Wx.Setting |> Repo.all() |> Enum.filter(&(&1.user_id == user.id)) |> Map.new(&{&1.key, &1.value})

  test "a theme and a new font row are written together" do
    user = user!("pat")
    theme = setting(user, "theme", "Notes")
    font = Web.new_id()

    assert {:ok, body} =
             Router.call("PUT", "settings", %{"settings" => [
               %{"id" => theme.id, "key" => "theme", "value" => "Rosé Pine", "revision" => theme.revision},
               %{"id" => font, "key" => "font", "value" => "rounded"}
             ]}, user) |> json()

    assert stored(user) == %{"theme" => "Rosé Pine", "font" => "rounded"}
    assert Enum.map(body["changes"], & &1["key"]) |> Enum.sort() == ["font", "theme"]
    assert Repo.get!(Wx.Setting, theme.id).revision == theme.revision + 1
  end

  test "a refused theme writes nothing: the font stays as it was" do
    user = user!("pat")
    theme = setting(user, "theme", "Notes")
    font = setting(user, "font", "theme")

    assert {:error, 422, %{error: "invalid"}} =
             Router.call("PUT", "settings", %{"settings" => [
               %{"id" => font.id, "key" => "font", "value" => "serif", "revision" => font.revision},
               %{"id" => theme.id, "key" => "theme", "value" => "No Such Theme", "revision" => theme.revision}
             ]}, user)

    assert stored(user) == %{"theme" => "Notes", "font" => "theme"}
    assert Repo.get!(Wx.Setting, font.id).revision == font.revision
  end

  test "a stale revision is a conflict with the current row, and writes nothing" do
    user = user!("pat")
    theme = setting(user, "theme", "Notes")
    font = setting(user, "font", "theme")

    assert {:error, 409, %{error: "conflict", current: current}} =
             Router.call("PUT", "settings", %{"settings" => [
               %{"id" => font.id, "key" => "font", "value" => "serif", "revision" => font.revision},
               %{"id" => theme.id, "key" => "theme", "value" => "Mint", "revision" => theme.revision - 1}
             ]}, user)

    assert (current[:id] || current["id"]) == theme.id
    assert stored(user) == %{"theme" => "Notes", "font" => "theme"}
  end

  test "a write's shape is checked first: at most one item for each setting there is, each key once, each item an object" do
    user = user!("pat")
    put = fn items -> Router.call("PUT", "settings", %{"settings" => items}, user) end
    most = map_size(Wx.Setting.allowed()) + Wx.Setting.saved_searches()

    too_many = for _ <- 0..most, do: %{"id" => Web.new_id(), "key" => "theme", "value" => "Mint"}
    assert {:error, 422, %{error: "invalid", message: message}} = put.(too_many)
    assert message =~ "at most #{most} settings"

    twice = [%{"id" => Web.new_id(), "key" => "theme", "value" => "Mint"}, %{"id" => Web.new_id(), "key" => "theme", "value" => "Notes"}]
    assert {:error, 422, %{message: "a setting's key appears twice"}} = put.(twice)

    assert {:error, 422, %{message: "each setting is an object" <> _}} = put.(["theme"])
    assert stored(user) == %{}
  end

  test "someone else's setting can't be written" do
    me = user!("pat")
    other = user!("sam")
    theirs = setting(other, "theme", "Notes")

    assert {:error, 404, _} =
             Router.call("PUT", "settings", %{"settings" => [%{"id" => theirs.id, "key" => "theme", "value" => "Mint", "revision" => theirs.revision}]}, me)

    assert stored(other) == %{"theme" => "Notes"}
  end
end
