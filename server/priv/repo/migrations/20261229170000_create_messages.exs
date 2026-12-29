defmodule Wx.Repo.Migrations.CreateMessages do
  use Ecto.Migration

  # A list's chat (Wx.Messages), and how far each person has read it.
  def change do
    create table(:messages, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :list_id, references(:lists, type: :binary_id), null: false
      # No foreign key: a share lock on a user could deadlock with the bump.
      add :author_id, :binary_id, null: false
      add :created_via, :text
      add :text, :text, null: false
      add :edited_at, :utc_datetime_usec
      add :revision, :bigint, null: false, default: 1
      add :deleted_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, inserted_at: :created_at)
    end

    create index(:messages, [:list_id])

    alter table(:list_preferences) do
      add :chat_read_through_id, :binary_id
    end
  end
end
