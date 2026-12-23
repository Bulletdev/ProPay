# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'MerchantsHandler', type: :request do
  def jpost(path, body)
    post path, Oj.dump(body, mode: :compat), auth_header.merge('CONTENT_TYPE' => 'application/json')
  end

  describe 'POST /v1/merchants' do
    before do
      stub_request(:post, 'https://api.stripe.com/v1/accounts').to_return(
        status: 200,
        body: Oj.dump({ 'id' => 'acct_abc', 'capabilities' => { 'pix_payments' => 'pending' } }, mode: :compat),
        headers: { 'Content-Type' => 'application/json' }
      )
    end

    it 'creates a merchant and returns 201' do
      jpost '/v1/merchants', { external_ref: 'effront', contact_email: 'ops@effront.gg' }
      expect(last_response.status).to eq(201)
      expect(json_body['data']['stripe_account_id']).to eq('acct_abc')
    end

    it 'returns 422 when required fields are missing' do
      jpost '/v1/merchants', { external_ref: 'effront' }
      expect(last_response.status).to eq(422)
    end
  end

  describe 'GET /v1/merchants/:ref' do
    before { create_merchant(external_ref: 'effront') }

    it 'returns the merchant with capability status' do
      get '/v1/merchants/effront', {}, auth_header
      expect(last_response.status).to eq(200)
      expect(json_body['data']['external_ref']).to eq('effront')
      expect(json_body['data']['pix_active']).to be(true)
    end

    it 'returns 404 for an unknown ref' do
      get '/v1/merchants/unknown', {}, auth_header
      expect(last_response.status).to eq(404)
    end
  end

  describe 'POST /v1/merchants/:ref/onboarding_link' do
    before do
      create_merchant(external_ref: 'effront', stripe_account_id: 'acct_x')
      stub_request(:post, 'https://api.stripe.com/v1/account_links').to_return(
        status: 200,
        body: Oj.dump({ 'url' => 'https://connect.stripe.com/s/abc' }, mode: :compat),
        headers: { 'Content-Type' => 'application/json' }
      )
    end

    it 'returns the onboarding url' do
      jpost '/v1/merchants/effront/onboarding_link', { refresh_url: 'https://e/r', return_url: 'https://e/d' }
      expect(last_response.status).to eq(200)
      expect(json_body['data']['url']).to eq('https://connect.stripe.com/s/abc')
    end
  end

  describe 'authentication' do
    it 'rejects unauthenticated requests' do
      post '/v1/merchants',
           Oj.dump({ external_ref: 'x', contact_email: 'a@b.c' }, mode: :compat),
           'CONTENT_TYPE' => 'application/json'
      expect(last_response.status).to eq(401)
    end
  end
end
