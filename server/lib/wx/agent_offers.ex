defmodule Wx.AgentOffers do
  @moduledoc """
  In a list with no agents, Assign and typing @ in a comment offer one: each of yours, or making one.
  WxCore's `AgentOffer`; `fixtures/agent_offers.json` has the cases both pass (what's typed after the
  @ is matched in the browser, `assets/js/mentions.js`).
  """

  # Every place you can add someone to: nobody's on any yet.
  @nobody "00000000-0000-0000-0000-000000000000"

  @doc "`mine`: your agents (`%{id, name}`). Each offer: `%{id, name, title}`; making one has no id or name."
  def offers(_mine, true = _list_has_agents, _can_add), do: []
  def offers(_mine, _list_has_agents, false = _can_add), do: []
  def offers([], _, _), do: [%{id: nil, name: nil, title: "Add an Agent…"}]
  def offers(mine, _, _), do: Enum.map(mine, &%{id: &1.id, name: &1.name, title: "Add #{&1.name}…"})

  @doc """
  What to offer in this list, and where the agent would be added (the list, or the shared folder it's in);
  nil: nothing. `people`: who's on the list.
  """
  def for_list(%Wx.User{} = user, list, people) do
    if list && not list.is_inbox && not Enum.any?(people, &(&1 && &1.kind == "agent")) do
      {kind, id} = if list.shared_folder_id, do: {"folder", list.shared_folder_id}, else: {"list", list.id}
      place = Enum.find(Wx.Agents.places(user, @nobody).free, &(&1.kind == kind and &1.id == id))
      offers = offers(Wx.Agents.list(user), false, place != nil)
      if offers != [], do: %{place: place, offers: offers}
    end
  end
end
