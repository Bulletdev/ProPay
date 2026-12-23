# frozen_string_literal: true

require 'httpx'
require 'openssl'
require 'json'

begin
  require 'stripe'
rescue LoadError
  # Gem optional: the provider falls back to raw httpx calls when it is absent.
end

# Stripe as a PIX processor behind ProPay, using Connect direct charges.
#
# Each charge is created on the merchant's connected account (Stripe-Account),
# with an application fee collected by the platform. PIX returns a QR code /
# copy-paste string in the PaymentIntent's next_action.
#
# The official `stripe` gem is used when available (robust webhook signature
# verification and idempotency); otherwise it falls back to raw httpx calls
# (see StripeHttp) against the Stripe REST API.
class StripeProvider < BaseProvider
  include StripeHttp

  DEFAULT_VERSION   = '2024-06-20'
  WEBHOOK_TOLERANCE = 300 # seconds

  def initialize(merchant: nil)
    super()
    @merchant = merchant
  end

  def create_charge(amount_cents:, description:, txid:, expires_in:)
    # With a merchant: Connect direct charge on its connected account (+ app fee).
    # Without a merchant: charge on the platform account (no fee) - used until the
    # Connect platform/merchant onboarding is in place.
    account_id = @merchant&.stripe_account_id
    fee        = account_id ? application_fee_for(amount_cents) : nil
    idem       = "propay-charge-#{txid}"

    # Newer accounts reject `payment_method_types` (dynamic payment methods).
    # Confirm server-side with an explicit PIX method and disable redirect methods.
    params = {
      amount: amount_cents,
      currency: 'brl',
      payment_method_data: { type: 'pix' },
      payment_method_options: { pix: { expires_after_seconds: expires_in } },
      automatic_payment_methods: { enabled: true, allow_redirects: 'never' },
      description: description,
      confirm: true,
      metadata: { propay_txid: txid }
    }
    params[:application_fee_amount] = fee if fee

    payment_intent = create_payment_intent(params, account_id: account_id, idempotency_key: idem)
    qr = dig_qr(payment_intent)

    {
      provider_id: payment_intent['id'],
      qr_code: qr['data'],
      qr_code_url: qr['image_url_png'] || qr['hosted_instructions_url'],
      expires_at: qr['expires_at'],
      status: payment_intent['status'],
      application_fee_cents: fee
    }
  end

  # txid is ignored (Stripe cancels by PaymentIntent id, carried as provider_id).
  def cancel_charge(provider_id: nil, **)
    raise ArgumentError, 'stripe cancel requires provider_id (PaymentIntent id)' unless provider_id

    cancel_payment_intent(provider_id, account_id: @merchant&.stripe_account_id)
    true
  end

  def verify_webhook(headers:, raw_body:)
    secret = ENV.fetch('PROPAY_STRIPE_WEBHOOK_SECRET', nil)
    return false unless secret

    signature = headers['HTTP_STRIPE_SIGNATURE'] || headers['Stripe-Signature'] || headers['stripe-signature']
    return false unless signature

    if stripe_gem?
      verify_with_gem(raw_body, signature, secret)
    else
      verify_manual(raw_body, signature, secret)
    end
  rescue StandardError
    false
  end

  private

  def stripe_gem?
    defined?(Stripe) && !ENV['PROPAY_STRIPE_FORCE_HTTPX']
  end

  def secret_key
    ENV.fetch('PROPAY_STRIPE_SECRET_KEY')
  end

  def api_version
    ENV.fetch('PROPAY_STRIPE_API_VERSION', DEFAULT_VERSION)
  end

  def application_fee_for(amount_cents)
    bps   = Integer(ENV.fetch('PROPAY_STRIPE_FEE_BPS', '0'))
    fixed = Integer(ENV.fetch('PROPAY_STRIPE_FEE_FIXED_CENTS', '0'))
    fee   = ((amount_cents * bps) / 10_000) + fixed
    fee.positive? ? fee : nil
  end

  # PaymentIntent next_action -> pix_display_qr_code, normalized to a plain hash.
  def dig_qr(payment_intent)
    na = payment_intent['next_action'] || {}
    qr = na['pix_display_qr_code'] || {}
    qr.is_a?(Hash) ? qr : {}
  end

  # create: gem primary, httpx fallback (StripeHttp).
  def create_payment_intent(params, account_id:, idempotency_key:)
    if stripe_gem?
      begin
        opts = { idempotency_key: idempotency_key, api_key: secret_key }
        opts[:stripe_account] = account_id if account_id
        obj = Stripe::PaymentIntent.create(params, opts)
        return JSON.parse(obj.to_json)
      rescue Stripe::APIConnectionError
        # fall through to the httpx fallback
      end
    end

    http_create_payment_intent(params, account_id: account_id, idempotency_key: idempotency_key)
  end

  def cancel_payment_intent(pi_id, account_id:)
    if stripe_gem?
      begin
        opts = { api_key: secret_key }
        opts[:stripe_account] = account_id if account_id
        Stripe::PaymentIntent.cancel(pi_id, {}, opts)
        return
      rescue Stripe::APIConnectionError
        # fall through
      end
    end

    http_cancel_payment_intent(pi_id, account_id: account_id)
  end

  def verify_with_gem(raw_body, signature, secret)
    Stripe::Webhook.construct_event(raw_body, signature, secret, tolerance: WEBHOOK_TOLERANCE)
    true
  rescue Stripe::SignatureVerificationError
    false
  end

  # Manual Stripe signature scheme: header "t=<ts>,v1=<sig>", where
  # sig = HMAC-SHA256(secret, "<ts>.<payload>"). Also enforces the tolerance window.
  def verify_manual(raw_body, signature, secret)
    timestamp, sigs = parse_signature_header(signature)
    return false unless timestamp && !sigs.empty?
    return false if (Time.now.to_i - timestamp.to_i).abs > WEBHOOK_TOLERANCE

    expected = OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.#{raw_body}")
    sigs.any? { |candidate| secure_compare?(candidate, expected) }
  end

  def parse_signature_header(signature)
    parts = signature.split(',').each_with_object({}) do |pair, acc|
      key, value = pair.split('=', 2)
      (acc[key] ||= []) << value
    end
    [parts['t']&.first, parts['v1'] || []]
  end
end
