defmodule Wx.Repo.Migrations.AddOidcToUsers do
  use Ecto.Migration

  def change do
    # Signing in with OIDC (Wx.OIDC): the provider, and its stable id ("sub") for the person.
    alter table(:users) do
      add :oidc_issuer, :string
      add :oidc_sub, :string
      # They closed "Sign in on your phone or computer" on the web.
      add :device_card_closed, :boolean, null: false, default: false
    end

    create unique_index(:users, [:oidc_issuer, :oidc_sub])
  end
end
