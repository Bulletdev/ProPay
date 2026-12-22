# frozen_string_literal: true

require 'spec_helper'

RSpec.describe StripeProvider do
  let(:merchant) { instance_double(Merchant, stripe_account_id: 'acct_test123') }
  let(:provider) { described_class.new(merchant: merchant) }
  let(:txid)     { 'abc123def456abc123def456abc123de' }

  # Force the raw httpx path so create/cancel are deterministic under webmock.
  around do |example|
    prev = ENV.fetch('PROPAY_STRIPE_FORCE_HTTPX', nil)
    ENV['PROPAY_STRIPE_FORCE_HTTPX'] = 'true'
    example.run
    ENV['PROPAY_STRIPE_FORCE_HTTPX'] = prev
  end

  describe '#create_charge' do
    let(:pi_body) do
      Oj.dump({
                'id' => 'pi_123',
                'status' => 'requires_action',
                'next_action' => {
                  'pix_display_qr_code' => {
                    'data' => '00020126580014br.gov.bcb.brcode',
                    'image_url_png' => 'https://stripe.com/qr.png',
                    'expires_at' => 1_900_000_000
                  }
                }
              }, mode: :compat)
    end

    before do
      stub_request(:post, 'https://api.stripe.com/v1/payment_intents')
        .to_return(status: 200, body: pi_body, headers: { 'Content-Type' => 'application/json' })
    end

    it 'returns the provider_id, qr_code and qr_code_url' do
      result = provider.create_charge(amount_cents: 2000, description: 'Test', txid: txid, expires_in: 3600)
      expect(result[:provider_id]).to eq('pi_123')
      expect(result[:qr_code]).to eq('00020126580014br.gov.bcb.brcode')
      expect(result[:qr_code_url]).to eq('https://stripe.com/qr.png')
    end

    it 'creates the charge on the connected account with an idempotency key' do
      provider.create_charge(amount_cents: 2000, description: 'T', txid: txid, expires_in: 3600)
      expect(WebMock).to have_requested(:post, 'https://api.stripe.com/v1/payment_intents')
        .with(headers: { 'Stripe-Account' => 'acct_test123', 'Idempotency-Key' => "propay-charge-#{txid}" })
    end

    it 'sends brl currency and the pix payment method in the body' do
      provider.create_charge(amount_cents: 2500, description: 'T', txid: txid, expires_in: 600)
      expect(WebMock).to(have_requested(:post, 'https://api.stripe.com/v1/payment_intents').with do |req|
        body = CGI.unescape(req.body)
        body.include?('currency=brl') &&
          body.include?('payment_method_data[type]=pix') &&
          body.include?('automatic_payment_methods[enabled]=true') &&
          body.include?('amount=2500')
      end)
    end

    context 'with an application fee configured' do
      around do |example|
        ENV['PROPAY_STRIPE_FEE_BPS'] = '200'
        example.run
        ENV.delete('PROPAY_STRIPE_FEE_BPS')
      end

      it 'computes and sends application_fee_amount' do
        result = provider.create_charge(amount_cents: 10_000, description: 'T', txid: txid, expires_in: 600)
        expect(result[:application_fee_cents]).to eq(200)
        expect(WebMock).to(have_requested(:post, 'https://api.stripe.com/v1/payment_intents').with do |req|
          req.body.include?('application_fee_amount=200')
        end)
      end
    end

    context 'without a merchant (platform charge)' do
      let(:provider) { described_class.new(merchant: nil) }

      it 'charges the platform account without a Stripe-Account header' do
        provider.create_charge(amount_cents: 2000, description: 'T', txid: txid, expires_in: 3600)
        expect(WebMock).to(have_requested(:post, 'https://api.stripe.com/v1/payment_intents').with do |req|
          req.headers.keys.none? { |k| k.casecmp('stripe-account').zero? }
        end)
      end
    end

    context 'when Stripe returns a non-2xx status' do
      before do
        stub_request(:post, 'https://api.stripe.com/v1/payment_intents')
          .to_return(status: 402, body: '{"error":{"message":"card_declined"}}')
      end

      it 'raises a RuntimeError' do
        expect do
          provider.create_charge(amount_cents: 2000, description: 'T', txid: txid, expires_in: 3600)
        end.to raise_error(RuntimeError, /Stripe API error/)
      end
    end
  end

  describe '#cancel_charge' do
    before do
      stub_request(:post, 'https://api.stripe.com/v1/payment_intents/pi_123/cancel')
        .to_return(status: 200, body: '{"id":"pi_123","status":"canceled"}')
    end

    it 'cancels the PaymentIntent by provider_id' do
      expect(provider.cancel_charge(txid: txid, provider_id: 'pi_123')).to be(true)
      expect(WebMock).to have_requested(:post, 'https://api.stripe.com/v1/payment_intents/pi_123/cancel')
        .with(headers: { 'Stripe-Account' => 'acct_test123' })
    end

    it 'raises when provider_id is missing' do
      expect do
        provider.cancel_charge(txid: txid)
      end.to raise_error(ArgumentError, /provider_id/)
    end
  end

  describe '#verify_webhook' do
    let(:payload) { '{"id":"evt_1","type":"payment_intent.succeeded"}' }
    let(:secret)  { ENV.fetch('PROPAY_STRIPE_WEBHOOK_SECRET') }

    def signature_header(timestamp, body, secret)
      sig = OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.#{body}")
      "t=#{timestamp},v1=#{sig}"
    end

    it 'accepts a valid signature' do
      headers = { 'HTTP_STRIPE_SIGNATURE' => signature_header(Time.now.to_i, payload, secret) }
      expect(provider.verify_webhook(headers: headers, raw_body: payload)).to be(true)
    end

    it 'rejects a tampered body' do
      headers = { 'HTTP_STRIPE_SIGNATURE' => signature_header(Time.now.to_i, payload, secret) }
      expect(provider.verify_webhook(headers: headers, raw_body: "#{payload}tampered")).to be(false)
    end

    it 'rejects a stale timestamp' do
      headers = { 'HTTP_STRIPE_SIGNATURE' => signature_header(Time.now.to_i - 10_000, payload, secret) }
      expect(provider.verify_webhook(headers: headers, raw_body: payload)).to be(false)
    end

    it 'rejects a missing signature header' do
      expect(provider.verify_webhook(headers: {}, raw_body: payload)).to be(false)
    end
  end
end
