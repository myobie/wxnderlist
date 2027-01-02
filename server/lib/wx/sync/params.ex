defmodule Wx.Sync.Params do
  @moduledoc false

  @doc "The client-supplied id, or a new one when absent. Errors on a malformed id."
  def id(params, key \\ "id") do
    case Map.get(params, key) do
      nil -> {:ok, Wx.UUIDv7.generate()}
      id -> if Wx.UUIDv7.valid?(id), do: {:ok, String.downcase(id)}, else: {:error, {:invalid, "#{key} is not a UUID"}}
    end
  end

  @doc "`:ok` if no row of `schema` has this id yet: for the second row a create makes (its maker's membership)."
  def free(schema, id), do: if(Wx.Repo.get(schema, id), do: {:error, :id_taken}, else: :ok)

  @doc "The base revision the client edited from."
  def revision(params) do
    case Map.get(params, "revision") do
      r when is_integer(r) and r >= 0 -> {:ok, r}
      _ -> {:error, {:invalid, "revision is required"}}
    end
  end

  @doc "Errors with a conflict carrying the current row when the base revision is stale."
  def check_revision(%{revision: current} = row, base) do
    if current == base, do: :ok, else: {:error, {:conflict, row}}
  end
end
