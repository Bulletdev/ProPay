# frozen_string_literal: true

class BaseProvider
  def create_charge(amount_cents:, description:, txid:, expires_in:)
    raise NotImplementedError, "#{self.class}#create_charge not implemented"
  end

  # provider_id is optional for backward compatibility: providers whose charge id
  # equals the ProPay txid (OpenPix) ignore it; Stripe needs it (PaymentIntent id).
  def cancel_charge(txid:, provider_id: nil)
    raise NotImplementedError, "#{self.class}#cancel_charge not implemented"
  end

  def verify_webhook(headers:, raw_body:)
    raise NotImplementedError, "#{self.class}#verify_webhook not implemented"
  end

  private

  def secure_compare?(left, right)
    return false unless left.bytesize == right.bytesize

    l = left.unpack('C*')
    r = 0
    right.each_byte { |byte| r |= byte ^ l.shift }
    r.zero?
  end
end
