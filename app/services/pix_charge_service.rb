# frozen_string_literal: true

require 'securerandom'

class PixChargeService
  def initialize(customer:, merchant: nil)
    @customer = customer
    @merchant = merchant
    @provider = build_provider
  end

  def create!(amount_cents:, description:, reference_type:, reference_id:,
              expires_in_seconds:, idempotency_key:, subscription_id: nil)
    existing = Charge.first(idempotency_key: idempotency_key)
    return existing if existing

    txid       = SecureRandom.hex(16)
    expires_at = Time.now.utc + expires_in_seconds

    result = @provider.create_charge(
      amount_cents: amount_cents,
      description: description,
      txid: txid,
      expires_in: expires_in_seconds
    )

    Charge.create(
      customer_id: @customer.id,
      merchant_id: @merchant&.id,
      subscription_id: subscription_id,
      txid: txid,
      provider: resolved_provider_name,
      provider_id: result[:provider_id],
      amount_cents: amount_cents,
      application_fee_cents: result[:application_fee_cents],
      status: 'active',
      qr_code: result[:qr_code],
      qr_code_url: result[:qr_code_url],
      reference_type: reference_type,
      reference_id: reference_id,
      expires_at: expires_at,
      idempotency_key: idempotency_key,
      metadata: Sequel.pg_json_wrap({})
    )
  end

  def cancel!(txid:)
    charge = Charge.first(txid: txid, customer_id: @customer.id)
    raise ArgumentError, "charge not found: #{txid}" unless charge
    raise ArgumentError, "charge not cancellable (status=#{charge.status})" unless charge.status == 'active'

    @provider.cancel_charge(txid: txid, provider_id: charge.provider_id)
    charge.update(status: 'cancelled')
    charge
  end

  private

  def build_provider
    case resolved_provider_name
    when 'stripe' then StripeProvider.new(merchant: @merchant)
    when 'efi'    then EfiProvider.new
    else OpenpixProvider.new
    end
  end

  # A merchant pins its own provider; otherwise fall back to the platform default.
  def resolved_provider_name
    @resolved_provider_name ||= @merchant&.provider || ENV.fetch('PROPAY_PROVIDER', 'openpix')
  end
end
