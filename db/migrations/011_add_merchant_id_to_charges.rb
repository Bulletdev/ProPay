# frozen_string_literal: true

# Links a charge to the merchant (connected account) that receives the funds.
# Nullable so existing Efi/OpenPix charges (no merchant) keep working unchanged.
Sequel.migration do
  change do
    alter_table(:propay_charges) do
      add_foreign_key :merchant_id, :propay_merchants, type: :Bignum, null: true
      add_column :application_fee_cents, Integer, null: true
      add_index :merchant_id
    end
  end
end
