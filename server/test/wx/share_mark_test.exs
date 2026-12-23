defmodule Wx.ShareMarkTest do
  @moduledoc "The faces on a shared row in the sidebar: the cases in fixtures/share_mark.json (WxCore passes the same ones)."
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.{Folders, FolderMembership, ListMembership, Repo, ShareMark, User, UUIDv7}

  @fixture Path.expand("../../../fixtures/share_mark.json", __DIR__) |> File.read!() |> Jason.decode!()

  for c <- @fixture["cases"] do
    @case c
    test c["name"] do
      me = user!("me")
      id = target!(me, @case["folder"])

      for %{"name" => name} = m <- @case["members"], m["user"] != "me" do
        row = %{id: UUIDv7.generate(), user_id: member!(me, name, m["kind"]), role: "editor", status: m["status"], sidebar_position: "a0"}
        if @case["folder"],
          do: Repo.insert!(struct!(FolderMembership, Map.put(row, :shared_folder_id, id))),
          else: Repo.insert!(struct!(ListMembership, Map.put(row, :list_id, id)))
      end

      people = ShareMark.marks(me, [id], [id])[id]
      {faces, more} = ShareMark.faces(people || [])
      names = Map.new(@case["members"], &{&1["user"], &1["name"]})
      assert Enum.map(faces, & &1.name) == Enum.map(@case["faces"], &names[&1])
      assert more == @case["more"]
      assert (people && ShareMark.label(people)) == @case["label"]
    end
  end

  test "a count too long for its circle is cut short" do
    assert Enum.map([2, 9, 10], &ShareMark.more_text/1) == ["+2", "+9", "9+"]
  end

  defp target!(me, false), do: list!(me, "Trip").id

  defp target!(me, true) do
    {:ok, %{value: folder}} = Folders.create_shared(me, %{"id" => UUIDv7.generate(), "title" => "Home"})
    folder.id
  end

  defp member!(_me, name, "person"), do: user!(name).id
  # Whose agent it is makes no difference.
  defp member!(me, name, "agent") do
    {:ok, %User{} = agent} = Wx.Agents.create_identity(me, name, nil)
    agent.id
  end
end
