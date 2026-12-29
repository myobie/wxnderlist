defmodule Wx.ItemQuery do
  @moduledoc """
  What a search looks for: pills ("due:today", "who:me", "tag:home") and words. An item has to match
  all of them. The smart lists are made of it too. The same rule as WxCore's `ItemQuery`;
  `fixtures/item_queries.json` has the cases both must pass.
  """
  import Ecto.Query
  alias Wx.User

  defstruct pills: [], words: ""

  @dues ~w(today tomorrow overdue week any none)
  @kinds ~w(todo page link file)
  @whos ~w(none agents my-agents)
  # Only one of these at a time: an item is never due on two days, or in two lists.
  @slots [:assigned, :by, :due, :kind, :list]

  # Each pill and word looks through the pages and comments: the first of them do, in a query with more.
  @most 20

  @doc "Reads a query as it's kept, or as someone types it."
  def parse(text) do
    {query, words} =
      text
      |> String.split()
      |> Enum.reduce({%__MODULE__{}, []}, fn part, {query, words} ->
        case pill(part) do
          nil -> {query, [part | words]}
          pill -> {add(query, pill), words}
        end
      end)

    %{query | words: words |> Enum.reverse() |> Enum.join(" ")}
  end

  @doc "How it's kept: the pills, then the words."
  def text(%__MODULE__{} = query), do: Enum.join(Enum.map(query.pills, &token/1) ++ List.wrap(if query.words != "", do: query.words), " ")

  @doc "Another pill. A second due date (list, kind, person) takes the first one's place."
  def add(%__MODULE__{pills: pills} = query, {slot, _} = pill) do
    at = if slot in @slots, do: Enum.find_index(pills, &(elem(&1, 0) == slot))

    cond do
      pill in pills -> query
      at -> %{query | pills: List.replace_at(pills, at, pill)}
      true -> %{query | pills: pills ++ [pill]}
    end
  end

  defp pill("#" <> rest = part), do: if([String.downcase(rest)] == Wx.Web.hashtags(part), do: {:tag, String.downcase(rest)})

  defp pill(part) do
    with [name, value] when value != "" <- String.split(part, ":", parts: 2) do
      lower = String.downcase(value)

      case String.downcase(name) do
        "who" when lower == "me" -> {:who, "me"}
        "assigned" -> {:assigned, value}
        "by" when value not in @whos -> {:by, value}
        "due" when lower in @dues -> {:due, lower}
        "is" when lower in ~w(starred completed) -> {:is, lower}
        "kind" when lower in @kinds -> {:kind, lower}
        "tag" -> {:tag, lower}
        "list" -> {:list, value}
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  defp token({name, value}), do: "#{name}:#{value}"

  # MARK: The smart lists

  @doc "What a smart list looks for until its person changes it."
  def standard("assigned"), do: parse("assigned:me")
  def standard("starred"), do: parse("is:starred")
  def standard("today"), do: parse("due:today")
  def standard("tomorrow"), do: parse("due:tomorrow")
  def standard("agents"), do: parse("assigned:my-agents")
  def standard("all"), do: parse("")
  def standard("completed"), do: parse("is:completed")

  @doc """
  What a smart list looks for, from its `smart_query.<kind>` setting: "auto" (or none) is its own; "?" and
  a query is the person's. Completed always has what's completed, and Agents what an agent has.
  """
  def smart(kind, "?" <> text) do
    query = parse(text)

    case kind do
      "completed" -> add(query, {:is, "completed"})
      "agents" -> if(Enum.any?(query.pills, &agent?/1), do: query, else: add(query, {:assigned, "my-agents"}))
      _ -> query
    end
  end

  def smart(kind, _), do: standard(kind)

  defp agent?({:assigned, who}), do: who not in ~w(me none)
  defp agent?(_), do: false

  # MARK: Matching

  @doc """
  Narrows a query of to-dos to the ones it finds, on lists `list_ids`. Only open ones, unless it asks for completed ones.
  """
  def narrow(tasks, %__MODULE__{} = query, %User{} = user, list_ids, today) do
    tasks = if {:is, "completed"} in query.pills, do: tasks, else: where(tasks, [t], not t.completed)
    tasks = query.pills |> Enum.take(@most) |> Enum.reduce(tasks, &only(&1, &2, user, list_ids, today))
    query.words |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true) |> Enum.uniq() |> Enum.take(@most) |> Enum.reduce(tasks, &Wx.Web.matching(&2, &1, list_ids))
  end

  defp only({:who, "me"}, q, user, _, _), do: where(q, [t], t.assignee_id == ^user.id or t.created_by_id == ^user.id)
  defp only({:assigned, "me"}, q, user, _, _), do: where(q, [t], t.assignee_id == ^user.id)
  defp only({:assigned, "none"}, q, _, _, _), do: where(q, [t], is_nil(t.assignee_id))
  defp only({:assigned, "agents"}, q, _, _, _), do: where(q, [t], t.assignee_id in subquery(agents()))
  defp only({:assigned, "my-agents"}, q, user, _, _), do: where(q, [t], t.assignee_id in subquery(where(agents(), [u], u.owner_id == ^user.id)))
  defp only({:assigned, id}, q, _, _, _), do: with_id(q, id, &where(&1, [t], t.assignee_id == ^&2))
  defp only({:by, "me"}, q, user, _, _), do: where(q, [t], t.created_by_id == ^user.id)
  defp only({:by, id}, q, _, _, _), do: with_id(q, id, &where(&1, [t], t.created_by_id == ^&2))
  defp only({:due, "today"}, q, _, _, today), do: where(q, [t], t.due_date <= ^today)
  defp only({:due, "tomorrow"}, q, _, _, today), do: where(q, [t], t.due_date == ^Date.add(today, 1))
  defp only({:due, "overdue"}, q, _, _, today), do: where(q, [t], t.due_date < ^today)
  defp only({:due, "week"}, q, _, _, today), do: where(q, [t], t.due_date >= ^today and t.due_date <= ^Date.add(today, 6))
  defp only({:due, "any"}, q, _, _, _), do: where(q, [t], not is_nil(t.due_date))
  defp only({:due, "none"}, q, _, _, _), do: where(q, [t], is_nil(t.due_date))
  defp only({:is, "starred"}, q, _, _, _), do: where(q, [t], t.starred)
  defp only({:is, "completed"}, q, _, _, _), do: where(q, [t], t.completed)
  defp only({:kind, kind}, q, _, _, _), do: where(q, [t], t.kind == ^kind)
  defp only({:list, id}, q, _, _, _), do: with_id(q, id, &where(&1, [t], t.list_id == ^&2))
  # A tag goes into a pattern: only what can be one.
  defp only({:tag, tag}, q, _, list_ids, _), do: if(Wx.Web.hashtags("#" <> tag) == [tag], do: Wx.Web.tagged(q, tag, list_ids), else: where(q, false))

  defp agents, do: from(u in User, where: u.kind == "agent", select: u.id)

  # Not an id: nobody's, and in no list.
  defp with_id(q, id, narrow), do: if(Wx.UUIDv7.valid?(id), do: narrow.(q, id), else: where(q, false))

  # MARK: In words

  @doc ~s(A query in words: "Due today, Me, “milk”". `names` has the people's and lists' names by id.)
  def describe(%__MODULE__{} = query, names) do
    words = if query.words == "", do: [], else: ["“#{query.words}”"]

    case Enum.map(query.pills, &label(&1, names)) ++ words do
      [] -> "Everything"
      parts -> Enum.join(parts, ", ")
    end
  end

  defp label({:who, "me"}, _), do: "Me"
  defp label({:assigned, "me"}, _), do: "Assigned to me"
  defp label({:assigned, "none"}, _), do: "Not assigned"
  defp label({:assigned, "agents"}, _), do: "Assigned to an agent"
  defp label({:assigned, "my-agents"}, _), do: "Assigned to my agents"
  defp label({:assigned, id}, names), do: "Assigned to " <> (names[id] || "someone")
  defp label({:by, "me"}, _), do: "Added by me"
  defp label({:by, id}, names), do: "Added by " <> (names[id] || "someone")
  defp label({:due, "today"}, _), do: "Due today"
  defp label({:due, "tomorrow"}, _), do: "Due tomorrow"
  defp label({:due, "overdue"}, _), do: "Overdue"
  defp label({:due, "week"}, _), do: "Due in the next 7 days"
  defp label({:due, "any"}, _), do: "Has a due date"
  defp label({:due, "none"}, _), do: "No due date"
  defp label({:is, "starred"}, _), do: "Starred"
  defp label({:is, "completed"}, _), do: "Completed"
  defp label({:kind, "todo"}, _), do: "To-dos"
  defp label({:kind, "page"}, _), do: "Pages"
  defp label({:kind, "link"}, _), do: "Links"
  defp label({:kind, "file"}, _), do: "Files"
  defp label({:tag, tag}, _), do: "#" <> tag
  defp label({:list, id}, names), do: "In " <> (names[id] || "a list that's gone")
end
