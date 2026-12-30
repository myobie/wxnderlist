defmodule Wx.Repo.Migrations.AddSnoozedUntilToReminders do
  use Ecto.Migration

  # When a snoozed reminder rings again. Null: it isn't snoozed.
  def change do
    alter table(:reminders) do
      add :snoozed_until, :utc_datetime_usec
    end
  end
end
