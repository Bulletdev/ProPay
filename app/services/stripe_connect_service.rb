# frozen_string_literal: true

require 'httpx'
require 'cgi'

# Manages Stripe Connect connected accounts (merchants) for the SaaS-platform /
# direct-charges model: create a connected account (v1 Connect, pix_payments
# capability), generate onboarding (hosted Account Link or embedded Account
# Session) and refresh capability status.
#
# Uses the stable v1 Connect API (/v1/accounts). The newer Accounts v2 core
# endpoints are preview/cohort-gated and were not available on this platform,
# so v1 is used throughout. The platform collects its cut per charge via
# application_fee_amount (see StripeProvider), not via account-level config.
#
# Connect must be enabled on the Stripe platform account first (test and live).
class StripeConnectService
  API_BASE         = 'https://api.stripe.com'
  DEFAULT_VERSION  = '2024-06-20'
  DEFAULT_ACCOUNT_TYPE = 'express'

  class StripeError < StandardError; end

  # Creates the connected account and persists a Merchant row.
  def create_account!(external_ref:, contact_email:, display_name: nil,
                      country: 'BR', entity_type: 'company')
    existing = Merchant.first(external_ref: external_ref)
    return existing if existing&.stripe_account_id

    account = post_form('/v1/accounts',
                        account_params(external_ref, contact_email, display_name, country, entity_type),
                        idempotency_key: "propay-merchant-#{external_ref}")
    persist_merchant!(existing, external_ref, country, account)
  end

  # Hosted onboarding: short-lived Stripe-hosted redirect URL.
  def onboarding_link!(merchant:, refresh_url:, return_url:)
    link = post_form('/v1/account_links', {
                       account: merchant.stripe_account_id,
                       refresh_url: refresh_url,
                       return_url: return_url,
                       type: 'account_onboarding',
                       collection_options: { fields: 'currently_due' }
                     })
    link['url']
  end

  # Embedded onboarding: returns a client_secret for @stripe/connect-js.
  # Must only be returned to the authenticated, authorized tenant user.
  def account_session_secret!(merchant:)
    # `account_session` is the parsed Stripe API response, not a web/Rack session.
    account_session = post_form(
      '/v1/account_sessions',
      { account: merchant.stripe_account_id, components: { account_onboarding: { enabled: true } } }
    )
    account_session['client_secret']
  end

  # Reconciles capability status onto the Merchant (call from webhook or on demand).
  def refresh_capabilities!(merchant:)
    account = get_json("/v1/accounts/#{merchant.stripe_account_id}")
    merchant.capabilities = Sequel.pg_json_wrap(extract_capabilities(account))
    merchant.status       = status_for(account)
    merchant.save_changes
    merchant
  end

  private

  def account_params(external_ref, contact_email, display_name, country, entity_type)
    {
      type: account_type,
      country: country,
      email: contact_email,
      business_type: entity_type,
      capabilities: requested_capabilities,
      metadata: { external_ref: external_ref, display_name: display_name || external_ref }
    }
  end

  def persist_merchant!(existing, external_ref, country, account)
    merchant = existing || Merchant.new(external_ref: external_ref, provider: 'stripe', country: country)
    merchant.stripe_account_id = account['id']
    merchant.status            = status_for(account)
    merchant.capabilities      = Sequel.pg_json_wrap(extract_capabilities(account))
    existing ? merchant.save_changes : merchant.save
    merchant
  end

  def account_type
    ENV.fetch('PROPAY_STRIPE_ACCOUNT_TYPE', DEFAULT_ACCOUNT_TYPE)
  end

  def requested_capabilities
    caps = { pix_payments: { requested: true } }
    caps[:card_payments] = { requested: true } if ENV['PROPAY_STRIPE_REQUEST_CARD'] == 'true'
    caps
  end

  # v1 accounts return a flat { capability_name => status } hash.
  def extract_capabilities(account)
    (account['capabilities'] || {}).each_with_object({}) do |(name, status), acc|
      acc[name.to_s] = status
    end
  end

  def status_for(account)
    extract_capabilities(account)['pix_payments'] == 'active' ? 'active' : 'onboarding'
  end

  def secret_key
    ENV.fetch('PROPAY_STRIPE_SECRET_KEY')
  end

  def api_version
    ENV.fetch('PROPAY_STRIPE_API_VERSION', DEFAULT_VERSION)
  end

  def base_headers
    { 'Authorization' => "Bearer #{secret_key}", 'Stripe-Version' => api_version }
  end

  def post_form(path, params, idempotency_key: nil)
    headers = base_headers.merge('Content-Type' => 'application/x-www-form-urlencoded')
    headers['Idempotency-Key'] = idempotency_key if idempotency_key

    response = http.post("#{API_BASE}#{path}", headers: headers, body: stripe_form_encode(params))
    parse!(response)
  end

  def get_json(path)
    parse!(http.get("#{API_BASE}#{path}", headers: base_headers))
  end

  def http
    HTTPX.with(timeout: { connect_timeout: 5, read_timeout: 20 })
  end

  def parse!(response)
    body = response.body.to_s
    unless (200..299).include?(response.status)
      raise StripeError, "Stripe Connect error: #{response.status} #{body[0, 500]}"
    end

    Oj.load(body, mode: :compat)
  end

  def stripe_form_encode(params, prefix = nil)
    params.flat_map do |key, value|
      field = prefix ? "#{prefix}[#{key}]" : key.to_s
      case value
      when Hash  then stripe_form_encode(value, field)
      when Array then value.map { |v| "#{CGI.escape(field)}[]=#{CGI.escape(v.to_s)}" }
      else ["#{CGI.escape(field)}=#{CGI.escape(value.to_s)}"]
      end
    end.join('&')
  end
end
