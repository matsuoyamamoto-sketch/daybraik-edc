# frozen_string_literal: true

module Exports
  # 割付群の出力の依頼（15-8。DS-12 7.5・決定 9）。割付（非盲検）の画面の「出力」タブからだけ依頼する。
  # 試験で rand.unblinded_view と export.blinded の両方が要る（入る前にアプリが確かめ、DB の unblinded.export_request_assignments が
  # もう一度確かめて監査証跡 export.request を書く）。非盲検の接続（edc_unblinded）で呼ぶ（edc_app は unblinded スキーマを使えない）。
  # 形式は csv・sas（sas を選ぶと DB が csv を足す）、条件は文字コードだけ（ラベルは日本語だけ。2026-12-17 のユーザーの決定）。
  # コミットの後に作成のジョブを積む（ワーカーも非盲検の接続で読む。Exports::Build）
  #
  #   Exports::RequestAssignments.call(ctx, study_id:, formats: ["csv", "sas"], encoding: "utf8")   # => Result(value: { id:, number: })
  module RequestAssignments
    FORMATS = %w[csv sas].freeze
    SQL = "SELECT unblinded.export_request_assignments($1, $2, $3::text[], $4::jsonb)"

    module_function

    def call(ctx, study_id:, formats:, encoding:)
      Access::Policy.authorize!(ctx, "rand.unblinded_view", study: study_id)
      Access::Policy.authorize!(ctx, "export.blinded", study: study_id)
      fmts = Array(formats).map(&:to_s).compact_blank.uniq
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.formats")) if fmts.empty? || (fmts - FORMATS).any?

      enc = encoding.to_s.presence || Settings::ENCODINGS.first
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.options")) unless Settings::ENCODINGS.include?(enc)

      number = "exp_#{ULID.generate}"
      id = Db::Scope.unblinded(ctx, studies: [ study_id ]) do |s|
        s.connection.select_value(SQL, "Exports", [ study_id, number, "{#{fmts.join(',')}}", { "encoding" => enc }.to_json ])
      end
      BuildJob.perform_later(study_id, id.to_i)
      Result.success({ id: id.to_i, number: })
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end
  end
end
