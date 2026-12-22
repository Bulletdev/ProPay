# frozen_string_literal: true

class Merchant < Sequel::Model(:propay_merchants)
  STATUSES = %w[pending onboarding active restricted disabled].freeze

  one_to_many :charges, class: :Charge, key: :merchant_id

  def before_create
    self.created_at ||= Time.now.utc
    self.updated_at ||= Time.now.utc
    super
  end

  def before_update
    self.updated_at = Time.now.utc
    super
  end

  # True when the connected account can actually accept the given payment method.
  def capability_active?(name)
    caps = capabilities || {}
    caps[name.to_s] == 'active'
  end

  def pix_active?
    capability_active?('pix_payments')
  end
end
