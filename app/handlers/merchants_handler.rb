# frozen_string_literal: true

# Connected-account (merchant) management for the Stripe Connect provider.
#   POST   /v1/merchants                      -> create connected account
#   GET    /v1/merchants/:ref                 -> show merchant + capability status
#   POST   /v1/merchants/:ref/onboarding_link -> hosted onboarding redirect URL
#   POST   /v1/merchants/:ref/account_session -> embedded onboarding client_secret
#   POST   /v1/merchants/:ref/refresh         -> re-sync capability status from Stripe
class MerchantsHandler
  def initialize(request, auth)
    @r    = request
    @auth = auth
  end

  def call
    # Terminal match: a bare `r.post` matches any remaining path, so POST /merchants
    # must be wrapped in r.is or it would shadow the /:ref sub-routes below.
    @r.is do
      @r.post do
        body         = parse_body
        external_ref = body['external_ref'].to_s
        contact      = body['contact_email'].to_s
        if external_ref.empty? || contact.empty?
          @r.halt(422, Oj.dump({ error: 'external_ref and contact_email required' }, mode: :compat))
        end

        merchant = connect.create_account!(
          external_ref: external_ref,
          contact_email: contact,
          display_name: body['display_name'],
          country: body.fetch('country', 'BR'),
          entity_type: body.fetch('entity_type', 'company')
        )
        @r.response.status = 201
        Oj.dump({ data: serialize(merchant) }, mode: :compat)
      rescue StripeConnectService::StripeError => e
        @r.halt(502, Oj.dump({ error: e.message }, mode: :compat))
      end
    end

    @r.on :ref do |ref|
      merchant = Merchant.first(external_ref: ref)
      @r.halt(404, Oj.dump({ error: 'merchant not found' }, mode: :compat)) unless merchant

      @r.get do
        Oj.dump({ data: serialize(merchant) }, mode: :compat)
      end

      @r.post 'onboarding_link' do
        body = parse_body
        url  = connect.onboarding_link!(
          merchant: merchant,
          refresh_url: body['refresh_url'].to_s,
          return_url: body['return_url'].to_s
        )
        Oj.dump({ data: { url: url } }, mode: :compat)
      rescue StripeConnectService::StripeError => e
        @r.halt(502, Oj.dump({ error: e.message }, mode: :compat))
      end

      @r.post 'account_session' do
        secret = connect.account_session_secret!(merchant: merchant)
        Oj.dump({ data: { client_secret: secret } }, mode: :compat)
      rescue StripeConnectService::StripeError => e
        @r.halt(502, Oj.dump({ error: e.message }, mode: :compat))
      end

      @r.post 'refresh' do
        updated = connect.refresh_capabilities!(merchant: merchant)
        Oj.dump({ data: serialize(updated) }, mode: :compat)
      rescue StripeConnectService::StripeError => e
        @r.halt(502, Oj.dump({ error: e.message }, mode: :compat))
      end
    end
  end

  private

  def connect
    @connect ||= StripeConnectService.new
  end

  def parse_body
    Oj.load(@r.body.read, mode: :compat) || {}
  end

  def serialize(merchant)
    {
      external_ref: merchant.external_ref,
      stripe_account_id: merchant.stripe_account_id,
      status: merchant.status,
      country: merchant.country,
      capabilities: merchant.capabilities || {},
      pix_active: merchant.pix_active?
    }
  end
end
