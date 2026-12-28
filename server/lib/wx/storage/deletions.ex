defmodule Wx.Storage.Deletions do
  @moduledoc """
  Bytes still to delete from storage. A row's deletion and its bytes' can't be one
  transaction, so the key is written here in the row's transaction (`later/1`) and goes once
  storage says the bytes are gone (`run/1`). What storage refused, or a crash left, is tried
  again every night (Wx.DeletedAtSweeper) until it works.
  """

  use Ecto.Schema
  import Ecto.Query
  require Logger
  alias Wx.Repo

  @primary_key {:key, :string, autogenerate: false}
  schema "storage_deletions" do
    field :attempts, :integer, default: 0
    field :created_at, :utc_datetime_usec
    field :due_at, :utc_datetime_usec
  end

  @batch 2_000

  @doc "These keys' bytes are to go (once it's `due_at`, if given). Call it in the transaction that deletes their rows."
  def later(keys, due_at \\ nil) do
    now = DateTime.utc_now()
    rows = for key <- Enum.uniq(keys), key != nil, do: %{key: key, attempts: 0, created_at: now, due_at: due_at}
    for chunk <- Enum.chunk_every(rows, 5_000), do: Repo.insert_all(__MODULE__, chunk, on_conflict: :nothing)
    :ok
  end

  @doc "This key's bytes are in use: they stay. Call it in the transaction that starts using them."
  def keep(key) do
    Repo.delete_all(from d in __MODULE__, where: d.key == ^key)
    :ok
  end

  @doc "Deletes the bytes of these keys (written by `later/1`), or of the ones tried least. Returns how many it couldn't."
  def run(keys \\ nil)
  def run([]), do: 0

  def run(keys) do
    query = if keys, do: from(d in __MODULE__, where: d.key in ^keys), else: from(d in due(), order_by: [d.attempts, d.created_at], limit: @batch)

    failed =
      for %{key: key} <- Repo.all(query), not deleted?(key) do
        Repo.update_all(from(d in __MODULE__, where: d.key == ^key), inc: [attempts: 1])
        key
      end

    if failed != [], do: Logger.warning("#{length(failed)} files' bytes couldn't be deleted from storage; they're tried again every night")
    length(failed)
  end

  @doc "How many are waiting that could have gone, and since when."
  def waiting, do: Repo.one(from d in due(), select: %{count: count(), oldest: min(d.created_at)})

  defp due, do: from(d in __MODULE__, where: is_nil(d.due_at) or d.due_at <= ^DateTime.utc_now())

  # Bytes that weren't there count as gone (S3 says so itself).
  defp deleted?(key) do
    with :ok <- Wx.Storage.delete(key) do
      Repo.delete_all(from d in __MODULE__, where: d.key == ^key)
      true
    else
      _ -> false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end
end
