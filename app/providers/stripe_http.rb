# frozen_string_literal: true

require 'httpx'
require 'cgi'

# Raw httpx calls and Stripe form encoding. Used as the fallback path when the
# stripe gem is unavailable (or forced off). Mixed into StripeProvider, whose
# #secret_key and #api_version it relies on.
module StripeHttp
  API_BASE = 'https://api.stripe.com/v1'

  private

  def http_create_payment_intent(params, account_id:, idempotency_key:)
    response = HTTPX.with(timeout: { connect_timeout: 5, read_timeout: 15 }).post(
      "#{API_BASE}/payment_intents",
      headers: stripe_headers(account_id: account_id, idempotency_key: idempotency_key),
      body: stripe_form_encode(params)
    )
    raise "Stripe API error: #{response.status} #{response.body}" unless [200, 201].include?(response.status)

    Oj.load(response.body.to_s, mode: :compat)
  end

  def http_cancel_payment_intent(pi_id, account_id:)
    response = HTTPX.with(timeout: { connect_timeout: 5, read_timeout: 15 }).post(
      "#{API_BASE}/payment_intents/#{pi_id}/cancel",
      headers: stripe_headers(account_id: account_id),
      body: ''
    )
    raise "Stripe API error: #{response.status} #{response.body}" unless response.status == 200

    Oj.load(response.body.to_s, mode: :compat)
  end

  def stripe_headers(account_id: nil, idempotency_key: nil)
    headers = {
      'Authorization' => "Bearer #{secret_key}",
      'Content-Type' => 'application/x-www-form-urlencoded',
      'Stripe-Version' => api_version
    }
    headers['Stripe-Account'] = account_id if account_id
    headers['Idempotency-Key'] = idempotency_key if idempotency_key
    headers
  end

  # Flattens nested hashes/arrays into Stripe's bracket form encoding.
  def stripe_form_encode(params, prefix = nil)
    params.flat_map do |key, value|
      field = prefix ? "#{prefix}[#{key}]" : key.to_s
      encode_pair(field, value)
    end.join('&')
  end

  def encode_pair(field, value)
    case value
    when Hash  then [stripe_form_encode(value, field)]
    when Array then value.map { |v| "#{escape(field)}[]=#{escape(v)}" }
    else ["#{escape(field)}=#{escape(value)}"]
    end
  end

  def escape(value)
    CGI.escape(value.to_s)
  end
end
