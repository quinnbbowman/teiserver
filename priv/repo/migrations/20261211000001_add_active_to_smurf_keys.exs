defmodule Teiserver.Repo.Migrations.AddActiveToSmurfKeys do
  use Ecto.Migration

  def change do
    alter table(:teiserver_account_smurf_keys) do
      add :active, :boolean, null: false, default: true
    end
  end
end
