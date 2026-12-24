# frozen_string_literal: true

module Sdv
  # SDV の一覧から開いたフォームの戻り先（ユーザーの決定 2026-12-09: 一覧から開いたフォームでは、記録の後に一覧へ戻る）。
  # 許すのは同じ試験の SDV の一覧の道だけで、問い合わせは絞り込みとページ（status・site・q・page）だけを組み立て直す
  # （開いたリダイレクトにしない）。それ以外は nil
  #
  #   Sdv::ReturnTo.safe(3, "/studies/3/sdv?status=todo&page=2")  # => "/studies/3/sdv?page=2&status=todo"
  #   Sdv::ReturnTo.safe(3, "https://evil.example/studies/3/sdv")  # => nil
  module ReturnTo
    KEYS = %w[status site q page].freeze

    module_function

    def safe(study_id, value)
      uri = parse(value)
      return nil unless uri && uri.scheme.nil? && uri.host.nil? && uri.path == list_path(study_id)

      query = Rack::Utils.parse_query(uri.query.to_s).slice(*KEYS).select { |_, v| v.is_a?(String) && v.present? }
      query.empty? ? uri.path : "#{uri.path}?#{query.to_query}"
    end

    # 一覧の今の絞り込み・ページを付けた道（一覧の行のリンクに戻り先として付ける）
    def for_list(study_id, filters, page)
      query = filters.slice(:status, :site, :q).merge(page: page.to_i > 1 ? page.to_i : nil).compact
      query.empty? ? list_path(study_id) : "#{list_path(study_id)}?#{query.to_query}"
    end

    def list_path(study_id) = Rails.application.routes.url_helpers.sdv_records_path(study_id)

    def parse(value)
      value.is_a?(String) && value.start_with?("/") ? URI.parse(value) : nil
    rescue URI::InvalidURIError
      nil
    end
  end
end
