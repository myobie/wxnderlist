defmodule Wx.Repo.Migrations.AddRecurrenceFrom do
  use Ecto.Migration

  # What a repeat counts from: null, the due date; "completed", the day it's completed.
  def change do
    alter table(:tasks) do
      add :recurrence_from, :text
    end
  end
end
