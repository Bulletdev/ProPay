# frozen_string_literal: true

require 'spec_helper'

RSpec.describe StripeConnectService do
  let(:service) { described_class.new }

  describe '#create_account!' do
    before do
      stub_request(:post, 'https://api.stripe.com/v1/accounts').to_return(
        status: 200,
        body: Oj.dump({ 'id' => 'acct_new123', 'capabilities' => { 'pix_payments' => 'pending' } }, mode: :compat),
        headers: { 'Content-Type' => 'application/json' }
      )
    end

    it 'creates and persists a merchant with the returned account id' do
      merchant = service.create_account!(external_ref: 'effront', contact_email: 'ops@effront.gg')
      expect(merchant.stripe_account_id).to eq('acct_new123')
      expect(merchant.external_ref).to eq('effront')
      expect(merchant.status).to eq('onboarding')
    end

    it 'inserts exactly one merchant row' do
      expect do
        service.create_account!(external_ref: 'effront', contact_email: 'ops@effront.gg')
      end.to change { Merchant.count }.by(1)
    end

    it 'requests the pix_payments capability for a BR account' do
      service.create_account!(external_ref: 'effront', contact_email: 'ops@effront.gg')
      expect(WebMock).to(have_requested(:post, 'https://api.stripe.com/v1/accounts').with do |req|
        body = CGI.unescape(req.body)
        body.include?('capabilities[pix_payments][requested]=true') &&
          body.include?('country=BR') &&
          body.include?('type=express')
      end)
    end

    it 'is idempotent once the merchant has an account id' do
      first  = service.create_account!(external_ref: 'effront', contact_email: 'ops@effront.gg')
      second = service.create_account!(external_ref: 'effront', contact_email: 'ops@effront.gg')
      expect(second.id).to eq(first.id)
      expect(WebMock).to have_requested(:post, 'https://api.stripe.com/v1/accounts').once
    end
  end

  describe '#onboarding_link!' do
    let(:merchant) { create_merchant(external_ref: 'effront', stripe_account_id: 'acct_x') }

    before do
      stub_request(:post, 'https://api.stripe.com/v1/account_links').to_return(
        status: 200,
        body: Oj.dump({ 'url' => 'https://connect.stripe.com/setup/abc' }, mode: :compat),
        headers: { 'Content-Type' => 'application/json' }
      )
    end

    it 'returns the hosted onboarding url' do
      url = service.onboarding_link!(merchant: merchant, refresh_url: 'https://e/r', return_url: 'https://e/done')
      expect(url).to eq('https://connect.stripe.com/setup/abc')
      expect(WebMock).to(have_requested(:post, 'https://api.stripe.com/v1/account_links').with do |req|
        req.body.include?('type=account_onboarding') && req.body.include?('account=acct_x')
      end)
    end
  end

  describe '#account_session_secret!' do
    let(:merchant) { create_merchant(external_ref: 'effront', stripe_account_id: 'acct_x') }

    before do
      stub_request(:post, 'https://api.stripe.com/v1/account_sessions').to_return(
        status: 200,
        body: Oj.dump({ 'client_secret' => 'acct_sess_secret' }, mode: :compat),
        headers: { 'Content-Type' => 'application/json' }
      )
    end

    it 'returns the embedded onboarding client_secret' do
      expect(service.account_session_secret!(merchant: merchant)).to eq('acct_sess_secret')
    end
  end

  describe '#refresh_capabilities!' do
    let(:merchant) do
      create_merchant(external_ref: 'effront', stripe_account_id: 'acct_x', status: 'onboarding', capabilities: {})
    end

    before do
      stub_request(:get, 'https://api.stripe.com/v1/accounts/acct_x').to_return(
        status: 200,
        body: Oj.dump({ 'id' => 'acct_x', 'capabilities' => { 'pix_payments' => 'active' } }, mode: :compat),
        headers: { 'Content-Type' => 'application/json' }
      )
    end

    it 'syncs the capability status and marks the merchant active' do
      updated = service.refresh_capabilities!(merchant: merchant)
      expect(updated.capabilities['pix_payments']).to eq('active')
      expect(updated.status).to eq('active')
    end
  end

  context 'when Stripe returns an error status' do
    before do
      stub_request(:post, 'https://api.stripe.com/v1/accounts').to_return(status: 400, body: '{"error":"bad"}')
    end

    it 'raises StripeError' do
      expect do
        service.create_account!(external_ref: 'x', contact_email: 'a@b.c')
      end.to raise_error(StripeConnectService::StripeError, /Stripe Connect error/)
    end
  end
end
