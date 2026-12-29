defmodule Wx.Repo.Migrations.AddDeletedBy do
  use Ecto.Migration
  @disable_ddl_transaction true
  @disable_migration_lock true

  # Who put it in the Trash (Wx.Trash). Nil for what was deleted before this, or by deleting an account.
  def change do
    for t <- [:tasks, :lists, :shared_folders] do
      alter table(t) do
        add_if_not_exists :deleted_by_id, :binary_id
      end
    end

    # A list's Trash, newest first.
    create_if_not_exists index(:tasks, [:list_id, :deleted_at], where: "deleted_at IS NOT NULL", concurrently: true, name: :tasks_trash_index)

    # An owner's deleted lists and folders (Wx.Trash.lists/1): part of every walk's first request (Reads.personal/1).
    for t <- [:list_memberships, :folder_memberships] do
      create_if_not_exists index(t, [:user_id], where: "deleted_at IS NOT NULL AND role = 'owner'", concurrently: true, name: :"#{t}_trash_index")
    end
  end
end
