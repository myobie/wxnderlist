defmodule Wx.SharingSheetTest do
  # fixtures/sharing_sheet.json: the same cases WxCore's SharingSheet passes.
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/sharing_sheet.json", __DIR__) |> File.read!() |> Jason.decode!()
  @external_resource Path.expand("../../../fixtures/sharing_sheet.json", __DIR__)

  defp sheet(c) do
    members =
      for m <- c["members"] do
        %{id: m["id"], user_id: m["user_id"], name: m["name"], role: m["role"], can_invite: m["can_invite"], accepted: m["accepted"],
          is_agent: m["is_agent"], agent_owner_id: m["agent_owner_id"], agent_owner_name: m["agent_owner_name"]}
      end

    Wx.SharingSheet.make(c["me"], String.to_existing_atom(c["subject"]), members,
      has_link: c["has_link"] || false, through_folder: c["through_folder"] || false)
  end

  for c <- @fixture["cases"] do
    test "sheet: #{c["name"]}" do
      c = unquote(Macro.escape(c))
      e = c["expect"]
      s = sheet(c)
      assert s.title == e["title"]
      assert s.heading == e["heading"]
      assert Atom.to_string(s.adding) == e["adding"]
      assert s.agents == e["agents"]
      assert s.note == e["note"]
      assert s.manages_link == e["manages_link"]
      assert s.through_folder == e["through_folder"]

      ending =
        case s.ending do
          :stop_sharing -> "stop_sharing"
          {:leave, id} -> %{"leave" => id}
          nil -> nil
        end

      assert ending == e["ending"]
      assert Enum.map(s.rows, &%{"id" => &1.id, "detail" => &1.detail, "is_me" => &1.is_me, "roles" => &1.roles, "removable" => &1.removable}) == e["rows"]
    end
  end

  for c <- @fixture["stop_sharing"] do
    test "stop sharing: #{c["name"]}" do
      c = unquote(Macro.escape(c))
      assert Wx.SharingSheet.stop_sharing_message(sheet(c), c["has_link"] || false) == c["message"]
    end
  end

  test "links never join as admin" do
    assert Wx.SharingSheet.link_roles() == ~w(editor commenter viewer)
    assert Enum.map(Wx.SharingSheet.link_roles(), &Wx.SharingSheet.verb/1) == ~w(Edit Comment View)
  end
end
