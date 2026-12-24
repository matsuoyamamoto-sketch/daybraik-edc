# frozen_string_literal: true

module Signatures
  # 責任医師の電子署名（DS-10 4.2、Part 11 §11.50・§11.70・§11.100・§11.200）。症例の施設の form.sign。
  # 署名の再認証（DS-02 8 章。そのセッションで最初の署名はログイン ID とパスワード、2 回目からはパスワードだけ）の後、
  # 1 件なら sig_sign、2 件以上なら sig_sign_batch（まとめての署名。ユーザーの決定 2026-12-09、DS-10 決定 11）を呼ぶ。
  # DB が条件（入力完了・ロック・権限・経路・設定・有効な署名がないこと）・内容のハッシュ・再認証の消費・監査証跡を受け持つ
  #
  #   Signatures::Sign.call(ctx, session:, study:, target_type: "subject", target_ids: [1, 2], password:, login: nil)
  #   # => Result(value: { signature_ids: [...], count: 2 })。再認証の誤りは REAUTH_REQUIRED（details[:locked]）
  #
  # 再認証と署名は別のトランザクション（Identity::Reauthenticate が再認証の記録を書いてコミットする）。署名が失敗しても
  # 再認証の記録は使われずに残り、2 分で使えなくなる（DS-10 4.5）。入力の誤りで再認証を無駄にしないよう、対象を先に確かめる
  module Sign
    TYPES = %w[subject form_instance].freeze
    MAX = 100
    SIGN_SQL = "SELECT sig_sign($1, $2, $3, $4)"
    BATCH_SQL = "SELECT unnest(sig_sign_batch($1, $2, $3::bigint[], $4))"

    module_function

    def call(ctx, session:, study:, target_type:, target_ids:, password:, login: nil)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      ids = Array(target_ids).map { Integer(_1.to_s, exception: false) }
      unless TYPES.include?(target_type.to_s) && ids.any? && ids.size <= MAX && ids.none?(&:nil?) && ids.uniq.size == ids.size
        raise ServiceError.new(:INVALID_INPUT, I18n.t("signatures.errors.targets", max: MAX))
      end

      Db::Scope.read(ctx, studies: [ study_id ]) { check_targets(ctx, study_id, target_type.to_s, ids) }
      Identity::Reauthenticate.sign(ctx, session:, login:, password:) do |reauth_id|
        signed = Db::Scope.write(ctx, studies: [ study_id ]) do
          conn = ApplicationRecord.lease_connection
          if ids.size == 1
            [ conn.select_value(SIGN_SQL, "Signatures", [ study_id, target_type.to_s, ids.first, reauth_id ]).to_i ]
          else
            conn.select_values(BATCH_SQL, "Signatures", [ study_id, target_type.to_s, "{#{ids.join(',')}}", reauth_id ]).map(&:to_i)
          end
        end
        { signature_ids: signed, count: signed.size }
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # 対象が試験にあり、閲覧と署名の権限がその施設にあること（DB も確かめる）
    def check_targets(ctx, study_id, target_type, ids)
      site_ids = if target_type == "subject"
        Subject.where(study_id:, id: ids).joins(:study_site).pluck("study_sites.site_id")
      else
        FormInstance.where(study_id:, id: ids).joins(event_instance: { subject: :study_site }).pluck("study_sites.site_id")
      end
      raise ServiceError.new(:NOT_FOUND) unless site_ids.size == ids.size

      site_ids.uniq.each do |site_id|
        Access::Policy.authorize!(ctx, "data.view", study: study_id, site: site_id)
        Access::Policy.authorize!(ctx, "form.sign", study: study_id, site: site_id)
      end
    end
  end
end
