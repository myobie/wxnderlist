defmodule Wx.Repo.Migrations.AddConnectedToMcpClients do
  use Ecto.Migration

  # Whether someone ever allowed this client. One nobody did is deleted after a week (Wx.MCP.Client.prune/1).
  # Those from before count as allowed: nobody knows.
  def up do
    alter table(:mcp_clients) do
      add :connected, :boolean, null: false, default: true
    end

    alter table(:mcp_clients) do
      modify :connected, :boolean, null: false, default: false
    end
  end

  def down do
    alter table(:mcp_clients) do
      remove :connected
    end
  end
end
