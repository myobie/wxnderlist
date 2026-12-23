defmodule Wx.ShareMark do
  @moduledoc """
  The faces on a shared list's or folder's row in the sidebar: the other people
  in it, in the order they joined. Agents show no face. WxCore's `ShareMark`
  passes the same cases (fixtures/share_mark.json).
  """
  import Ecto.Query
  alias Wx.{FolderMembership, ListMembership, Repo, User}

  @doc """
  The other people in these lists and shared folders, by its id. One with only
  you (and agents) in it isn't there. A membership's id is a UUIDv7, so its
  order is when it was made.
  """
  def marks(%User{} = user, list_ids, folder_ids) do
    lists = from m in ListMembership, where: m.list_id in ^list_ids, select: %{id: m.list_id}
    folders = from m in FolderMembership, where: m.shared_folder_id in ^folder_ids, select: %{id: m.shared_folder_id}
    Enum.group_by(people(lists, user) ++ people(folders, user), & &1.id, & &1.user)
  end

  defp people(query, user) do
    Repo.all(
      from m in query,
        join: u in User, on: u.id == m.user_id,
        where: m.status == "accepted" and is_nil(m.deleted_at) and u.id != ^user.id and u.kind != "agent",
        order_by: m.id,
        select_merge: %{user: struct(u, [:id, :name, :avatar_key, :kind])}
    )
  end

  @doc "Whose faces show, and how many people the count after them stands for: up to two faces, else the first and the rest."
  def faces(people) when length(people) <= 2, do: {people, 0}
  def faces([first | rest]), do: {[first], length(rest)}

  @doc "The count's words, short enough for its circle."
  def more_text(more) when more > 9, do: "9+"
  def more_text(more), do: "+#{more}"

  @doc "The tooltip: up to three names, then how many others."
  def label(people) do
    {named, rest} = Enum.split(people, 3)

    others =
      case length(rest) do
        0 -> []
        1 -> ["1 other"]
        n -> ["#{n} others"]
      end

    case Enum.map(named, & &1.name) ++ others do
      [one] -> "Shared with #{one}"
      all -> "Shared with #{all |> Enum.drop(-1) |> Enum.join(", ")} and #{List.last(all)}"
    end
  end
end
