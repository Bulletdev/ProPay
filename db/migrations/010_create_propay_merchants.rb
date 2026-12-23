# frozen_string_literal: true

# Connected accounts (merchants) for the Stripe Connect provider.
# A merchant is a business that receives funds; distinct from a customer (the payer).
# external_ref is the consuming platform's own merchant identifier (e.g. an Effront org id).
Sequel.migration do
  change do
    create_table(:propay_merchants) do
      primary_key :id, type: :Bignum
      String  :external_ref,     null: false, unique: true
      String  :provider,         null: false, default: 'stripe'
      String  :stripe_account_id, unique: true
      String  :country,          null: false, default: 'BR'
      String  :status,           null: false, default: 'pending'
      column  :capabilities, :jsonb, default: Sequel.lit("'{}'::jsonb")
      column  :metadata,     :jsonb, default: Sequel.lit("'{}'::jsonb")
      column  :created_at, 'timestamptz', null: false, default: Sequel.lit('NOW()')
      column  :updated_at, 'timestamptz', null: false, default: Sequel.lit('NOW()')

      index :provider
      index :status
    end
  end
end
