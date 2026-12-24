module ApplicationHelper
  # TOTP の登録用の QR コード（DS-02 5.1）。rqrcode が作る SVG（四角の並びだけで、利用者の文字列は入らない）
  def totp_qr_svg(uri)
    svg = RQRCode::QRCode.new(uri).as_svg(module_size: 4, offset: 16, fill: "fff", use_path: true, viewbox: true,
                                          svg_attributes: { class: "totp-qr", role: "img" })
    svg.sub(/\A<\?xml[^>]*\?>/, "").html_safe # rubocop:disable Rails/OutputSafety
  end

  def password_rules = Identity::PasswordPolicy.rules_text

  def local_time(time, user = Current.actor, format: :long)
    return "" if time.nil?

    l(time.in_time_zone(user&.time_zone.presence || "Asia/Tokyo"), format:)
  end
end
