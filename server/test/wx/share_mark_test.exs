defmodule Wx.ShareMarkTest do
  @moduledoc "The mark on a shared row in the sidebar: the cases in fixtures/share_mark.json (WxCore passes the same ones)."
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

      names = ShareMark.marks(me, [id], [id])[id]
      assert (names && ShareMark.label(names)) == @case["label"]
    end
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
