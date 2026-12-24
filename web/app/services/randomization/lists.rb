# frozen_string_literal: true

module Randomization
  # 割付表の登録・使用中止（DS-09 7 章、URS-RND-003）。試験で rand.list_upload と rand.unblinded_view の両方を持つ人が画面から。
  # 非盲検の接続（edc_unblinded）で rand_list_upload・rand_list_retire を呼ぶ。監査証跡（行数・SHA-256・理由。群なし）は DB が書く。
  # 確認（preview）は同じ関数を取り消すトランザクションで呼び、DB の確かめ（群・層・水準・順番の重なり・割付番号）を登録の前に見せる。
  # ファイルは保存しない（確認と登録で同じファイルを送り、SHA-256 が確認のときと同じことを確かめる）
  #
  #   Randomization::Lists.preview(ctx, study_id:, design:, file_name:, bytes:, reason:)   # => Result(value: 確認の要約)
  #   Randomization::Lists.upload(ctx, study_id:, design:, file_name:, bytes:, reason:, expected_sha256:)   # => Result(value: { id:, rows: })
  #   Randomization::Lists.retire(ctx, study_id:, list_id:, reason:)
  module Lists
    UPLOAD_SQL = "SELECT rand_list_upload($1, $2, $3::jsonb, $4, $5)"
    RETIRE_SQL = "SELECT 1 FROM rand_list_retire($1, $2, $3)" # 戻り値のない関数（void）

    module_function

    def preview(ctx, study_id:, design:, file_name:, bytes:, reason:)
      guard(ctx, study_id) do
        read = read_file(file_name, bytes, design)
        Db::Scope.unblinded(ctx, studies: [ study_id ], rollback: true) { |s| upload_sql(s, study_id, design, read, reason) }
        Result.success(summary(read, design))
      end
    end

    def upload(ctx, study_id:, design:, file_name:, bytes:, reason:, expected_sha256:)
      guard(ctx, study_id) do
        read = read_file(file_name, bytes, design)
        raise ServiceError.new(:STALE_OBJECT, I18n.t("randomization.lists.changed_file")) unless read.sha256_hex == expected_sha256.to_s

        id = Db::Scope.unblinded(ctx, studies: [ study_id ]) { |s| upload_sql(s, study_id, design, read, reason) }
        Result.success({ id:, rows: read.rows.size, file_name: read.file_name })
      end
    end

    def retire(ctx, study_id:, list_id:, reason:)
      guard(ctx, study_id) do
        list = Integer(list_id, exception: false) or raise ServiceError.new(:NOT_FOUND)
        Db::Scope.unblinded(ctx, studies: [ study_id ]) do |s|
          s.connection.select_value(RETIRE_SQL, "Randomization", [ study_id, list, reason.to_s ])
        end
        Result.success(list)
      end
    end

    def guard(ctx, study_id)
      Access::Policy.authorize!(ctx, "rand.unblinded_view", study: study_id)
      Access::Policy.authorize!(ctx, "rand.list_upload", study: study_id)
      yield
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def read_file(file_name, bytes, design)
      read = ListFile.read(file_name:, bytes:)
      errors = read.errors.map { { path: _1.path, message: _1.message } }
      errors = stratum_errors(read.rows, design) if errors.empty?
      return read if errors.empty?

      raise ServiceError.new(:INVALID_INPUT, I18n.t("randomization.lists.file_errors"), { errors: })
    end

    # 層の水準が spec の水準・選択肢にあるか（levels のない選択肢の因子は DB が確かめないため。使われない層を作らない）。
    # 形（因子の数・順・項目名）は DB が確かめる。層ごとに 1 つだけ返す
    def stratum_errors(rows, design)
      rows.map { _1["stratum"] }.uniq.first(1000).filter_map do |stratum|
        parts = stratum.to_s.split("|")
        next unless parts.size == design.factors.size

        bad = design.factors.zip(parts).find do |factor, part|
          codes = design.level_codes(factor["item"])
          item, level = part.split("=", 2)
          codes && item == factor["item"] && !codes.include?(level.to_s)
        end
        bad && { path: stratum, message: I18n.t("randomization.lists.unknown_level", item: bad[0]["item"], level: bad[1].split("=", 2)[1]) }
      end
    end

    # 割付表は割付（design.id。群ごとの割付。DS-09 決定 22）ごと
    def upload_sql(scope, study_id, design, read, reason)
      scope.connection.select_value(UPLOAD_SQL, "Randomization", [ study_id, design.id, read.rows.to_json, read.sha256_hex, reason.to_s ])
    end

    # 層ごと・群ごとの行数（確認の画面。群の並びは spec の順）
    def summary(read, design)
      codes = design.arms.map { _1["code"] }
      strata = read.rows.group_by { _1["stratum"] }.sort.map do |stratum, rows|
        { stratum:, rows: rows.size, counts: codes.to_h { |c| [ c, rows.count { _1["arm"] == c } ] },
          rand_no: rows.any? { _1["rand_no"] } }
      end
      { file_name: read.file_name, sha256: read.sha256_hex, format: read.format, rows: read.rows.size, strata:,
        arms: codes.map { { code: _1, name: design.arm_name(_1) } } }
    end
  end
end
