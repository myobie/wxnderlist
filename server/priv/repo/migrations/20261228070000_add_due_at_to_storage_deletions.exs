defmodule Wx.Repo.Migrations.AddDueAtToStorageDeletions do
  use Ecto.Migration

  # When the bytes may go: a profile picture's upload nobody used goes two days after it was asked for. Null: now.
  def change do
    alter table(:storage_deletions) do
      add :due_at, :utc_datetime_usec
    end
  end
end
