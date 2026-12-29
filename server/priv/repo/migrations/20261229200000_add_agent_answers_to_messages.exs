defmodule Wx.Repo.Migrations.AddAgentAnswersToMessages do
  use Ecto.Migration

  # A message that mentions an agent: when each one picked it up (`{"<agent id>": "<time>"}`),
  # and, on an agent's own message, which one it answers (Wx.ChatWork).
  def change do
    alter table(:messages) do
      add :picked_up, :map, null: false, default: %{}
      # No foreign key: the message it answers may be deleted for good first.
      add :answers_id, :binary_id
    end
  end
end
