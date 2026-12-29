defmodule Wx.PresenceTimeline do
  @moduledoc """
  Who has each to-do open, and since when: what a row's presence capsule is drawn from
  (WxCore's PresenceTimeline; fixtures/presence-capsule.json's "timeline" cases). The web
  app keeps one per page: `update/4` records each arrival and departure at the time it's
  seen, `prune/2` lets go of what has finished leaving. Times are seconds (floats).
  A capsule is `%{viewers: [%{user, joined, left}], appeared, vanished}`.
  """

  # People found on opening a list appear as they are, without arriving.
  @long_ago 0
  @settle 1.0
  @vanish 0.4
  @leave 0.24

  defstruct list_id: nil, settle_until: 0, capsules: %{}

  @doc "The people on the open list now: `[%{user_id, open}]`."
  def update(%__MODULE__{} = t, people, list_id, now) do
    t = if list_id != t.list_id, do: %__MODULE__{list_id: list_id, settle_until: now + @settle}, else: t
    settling = now < t.settle_until

    {open, order} =
      Enum.reduce(people, {%{}, []}, fn
        %{open: nil}, acc -> acc
        %{user_id: user, open: task}, {open, order} ->
          users = Map.get(open, task, [])
          order = if Map.has_key?(open, task), do: order, else: order ++ [task]
          {Map.put(open, task, if(user in users, do: users, else: users ++ [user])), order}
      end)

    tasks = Enum.sort(Map.keys(t.capsules)) ++ Enum.reject(order, &Map.has_key?(t.capsules, &1))

    capsules =
      Enum.reduce(tasks, t.capsules, fn task, capsules ->
        users = Map.get(open, task, [])
        capsule = capsules[task]

        capsule =
          if users != [] and (capsule == nil or capsule.vanished != nil),
            do: %{viewers: [], appeared: if(settling, do: @long_ago, else: now), vanished: nil},
            else: capsule

        if capsule == nil or capsule.vanished != nil,
          do: capsules,
          else: Map.put(capsules, task, step(capsule, users, now, settling))
      end)

    %{t | capsules: capsules}
  end

  defp step(c, users, now, settling) do
    viewers = Enum.map(c.viewers, &if(&1.left == nil and &1.user not in users, do: %{&1 | left: now}, else: &1))

    viewers =
      Enum.reduce(users, viewers, fn user, viewers ->
        case Enum.find(viewers, &(&1.user == user)) do
          %{left: nil} -> viewers
          old ->
            joined = if c.appeared == now or settling, do: c.appeared, else: now
            List.delete(viewers, old) ++ [%{user: user, joined: joined, left: nil}]
        end
      end)

    %{c | viewers: viewers, vanished: if(users == [], do: now)}
  end

  @doc "Without what has finished leaving."
  def prune(%__MODULE__{} = t, now) do
    capsules =
      for {task, c} <- t.capsules, c.vanished == nil or now - c.vanished < @vanish, into: %{} do
        if c.vanished, do: {task, c}, else: {task, %{c | viewers: Enum.filter(c.viewers, &(&1.left == nil or now - &1.left < @leave))}}
      end

    %{t | capsules: capsules}
  end

  @doc "When `prune/2` next has something to let go of (nil: nothing)."
  def next_prune(%__MODULE__{capsules: capsules}) do
    capsules
    |> Map.values()
    |> Enum.flat_map(fn
      %{vanished: v} when v != nil -> [v + @vanish]
      c -> for %{left: l} <- c.viewers, l != nil, do: l + @leave
    end)
    |> Enum.min(fn -> nil end)
  end

  @doc "What the hover and screen readers say."
  def label([]), do: ""
  def label([name]), do: "#{name} has it open"
  def label(names), do: "#{names |> Enum.drop(-1) |> Enum.join(", ")} and #{List.last(names)} have it open"
end
