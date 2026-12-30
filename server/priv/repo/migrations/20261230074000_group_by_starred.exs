defmodule Wx.Repo.Migrations.GroupByStarred do
  use Ecto.Migration

  # Group by starred (Wx.Grouping.choices(nil)).
  def up, do: known("'none', 'tag', 'date', 'added', 'starred', 'person', 'agent', 'status'")

  def down do
    execute "UPDATE list_preferences SET group_by = 'none' WHERE group_by = 'starred'"
    known("'none', 'tag', 'date', 'added', 'person', 'agent', 'status'")
  end

  defp known(choices) do
    drop constraint(:list_preferences, :group_by_is_known)
    create constraint(:list_preferences, :group_by_is_known, check: "group_by IN (#{choices})")
  end
end
