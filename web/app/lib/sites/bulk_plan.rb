# frozen_string_literal: true

module Sites
  # 施設の一括登録・更新の計画（DS-04 6.2、6.3）。何も書かない計算で、画面の取り込み・MCP の site_plan・適用・申請の承認で同じ
  #
  #   plan = Sites::BulkPlan.call(ctx, study:, rows:)   # site.manage を確かめ、読み取りのスコープで計算する（不可なら ServiceError）
  #   plan = Sites::BulkPlan.build(ctx, study:, rows:)  # Db::Scope の中で（適用・承認は書き込みのスコープの中で計算し直す）
  #
  # rows は MCP の site_plan の rows の形（文字列のキー。name は { "ja" => …, "en" => … }。確認の印は true・false）。
  # 空の値・省いた項目は「変えない」。画面の取り込み（CSV・Excel）は Sites::ImportFile がこの形にする。
  # 施設は試験ごとに持つ（2026-12-16 のユーザーの決定で施設マスタをなくした）。施設番号（site）を省いた行は新しい施設で、
  # 3 桁の連番（001 から）を付ける。医療機関コードを省いた新しい施設には DB が S＋6 桁を付ける
  class BulkPlan
    MAX_ROWS = 500
    KEYS = (%w[site institution_code name status] + StudySite::CHECKS + %w[timezone]).freeze
    TEXT_KEYS = (KEYS - %w[name] - StudySite::CHECKS).freeze
    TIMEZONES_SQL = "SELECT name FROM pg_timezone_names WHERE name = ANY ($1::text[])"

    def self.call(ctx, study:, rows:)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      Access::Policy.authorize!(ctx, "site.manage", study: study_id)
      Db::Scope.read(ctx, studies: [ study_id ]) { build(ctx, study: study_id, rows:) }
    end

    def self.build(_ctx, study:, rows:) = new(study, rows).build

    def initialize(study, rows)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @input = rows
      @bad = Set.new # 形式のエラーがあり、照合しない行
    end

    def build
      @study = Study.find(@study_id)
      @rows = []
      @plan = Plan.new(study: @study, rows: @rows)
      return @plan.finish unless rows_ok?

      @input.each_with_index { |raw, i| @rows << normalize(raw, i) }
      check_timezones
      check_duplicates
      load_state
      @rows.each_with_index { |row, i| match(row, i) unless @bad.include?(i) }
      @plan.finish
    end

    private

    def t(key, **) = I18n.t("sites.plan.#{key}", **)

    def error(path, message, row: nil)
      @bad << row if row
      @plan.error(path, message)
    end

    def rows_ok?
      unless @input.is_a?(Array) && @input.any?
        error("rows", t(:no_rows))
        return false
      end
      return true if @input.size <= MAX_ROWS

      error("rows", t(:too_many_rows, max: MAX_ROWS, count: @input.size))
      false
    end

    # ---- 行の形と値の形式（DS-04 6.2）
    def normalize(raw, i)
      path = "rows/#{i}"
      unless raw.is_a?(Hash)
        error(path, t(:row_shape), row: i)
        return {}
      end

      raw = raw.transform_keys(&:to_s)
      unknown = raw.keys - KEYS
      error(path, t(:unknown_keys, keys: unknown.join(", ")), row: i) if unknown.any?
      row = {}
      TEXT_KEYS.each { |k| (v = text(raw[k])) && row[k] = v }
      StudySite::CHECKS.each { |k| row[k] = raw[k] unless raw[k].nil? || raw[k] == "" } # true・false 以外は形式のエラー
      name = name_of(raw["name"], path, i)
      row["name"] = name if name.present?
      check_formats(row, path, i)
      row
    end

    def text(value) = value.nil? ? nil : value.to_s.strip.presence

    def name_of(value, path, i)
      return nil if value.nil?
      unless value.is_a?(Hash)
        error("#{path}/name", t(:name_shape), row: i)
        return nil
      end

      value = value.transform_keys(&:to_s)
      error("#{path}/name", t(:name_shape), row: i) if (value.keys - %w[ja en]).any?
      { "ja" => text(value["ja"]), "en" => text(value["en"]) }.compact
    end

    def check_formats(row, path, i)
      format_error = ->(key) { error("#{path}/#{key}", t("format.#{key}", value: row[key]), row: i) }
      format_error.call("site") if row["site"] && !StudySite::SITE_CODE.match?(row["site"])
      format_error.call("institution_code") if row["institution_code"] && !StudySite::INSTITUTION_CODE.match?(row["institution_code"])
      format_error.call("status") if row["status"] && !StudySite::STATUSES.include?(row["status"])
      StudySite::CHECKS.each { |k| format_error.call(k) if row.key?(k) && ![ true, false ].include?(row[k]) }
      row["name"]&.each do |lang, v|
        error("#{path}/name/#{lang}", t(:name_too_long, max: StudySite::NAME_MAX), row: i) if v.length > StudySite::NAME_MAX
      end
    end

    # 時刻帯は DB と同じ一覧（pg_timezone_names）で確かめる
    def check_timezones
      names = @rows.filter_map { _1["timezone"] }.uniq
      return if names.empty?

      list = PG::TextEncoder::Array.new.encode(names)
      valid = ApplicationRecord.lease_connection.select_values(TIMEZONES_SQL, "Sites::BulkPlan", [ list ]).to_set
      @rows.each_with_index do |row, i|
        next if row["timezone"].nil? || valid.include?(row["timezone"])

        error("rows/#{i}/timezone", t("format.timezone", value: row["timezone"]), row: i)
      end
    end

    # 施設番号・医療機関コードが行の中で重複していないこと
    def check_duplicates
      { "site" => :duplicate_site, "institution_code" => :duplicate_institution }.each do |key, msg|
        first = {}
        @rows.each_with_index do |row, i|
          v = row[key] or next
          if first.key?(v)
            error("rows/#{i}/#{key}", t(msg, value: v, row: first[v]), row: i)
          else
            first[v] = i
          end
        end
      end
    end

    def load_state
      @existing = StudySite.where(study_id: @study_id).index_by(&:site_code)
      @by_institution = @existing.values.index_by(&:institution_code)
      @used_codes = (@existing.keys + @rows.filter_map { _1["site"] }).to_set # 自動の連番が避ける施設番号
    end

    # ---- 行の照合（DS-04 6.3）
    def match(row, i)
      ss = row["site"] && @existing[row["site"]]
      ss ? match_existing(row, i, ss) : match_new(row, i)
    end

    # 施設番号が試験にある: その施設の更新（名称・医療機関コードも変えられる）
    def match_existing(row, i, ss)
      path = "rows/#{i}"
      return unless institution_ok?(row, path, ss)

      before = ss.slice(*StudySite::ATTRIBUTES).to_h
      after = before.merge(row.slice(*StudySite::ATTRIBUTES)).merge(names_of(row))
      diff = after.keys.reject { after[_1] == before[_1] }
      to = row["status"]
      status_change = to && to != ss.status
      return error(path, t(:closed, site: ss.site_code)) if ss.closed? && (diff.any? || status_change)
      return error(path, t(:cancelled, site: ss.site_code)) if ss.cancelled? && diff.any? # 準備中に戻してから変える
      return unless checks_kept?(ss, after, to, path)

      if status_change
        keys = Status.missing(study: @study, site_id: ss.site_id, study_site: ss, from: ss.status, to:, checks: after)
        return error("#{path}/status", Status.message(keys, from: ss.status, to:)) if keys.any?
      end

      base = { "row" => i, "site" => ss.site_code, "id" => ss.id, "lock_version" => ss.lock_version }
      @plan.add_change({ "kind" => "change", **base, "before" => before.slice(*diff), "after" => after.slice(*diff) }) if diff.any?
      @plan.add_change({ "kind" => "status", **base, "from" => ss.status, "to" => to }) if status_change
      @plan.unchanged += 1 if diff.empty? && !status_change
    end

    # 施設番号が試験にない（省いた）: 新しい施設を準備中で追加する。施設番号を省けば 3 桁の連番を付ける
    def match_new(row, i)
      path = "rows/#{i}"
      name = row.dig("name", "ja")
      return error("#{path}/name", t(:name_required)) unless name
      return unless institution_ok?(row, path, nil)

      same = @existing.values.select { _1.name_ja == name }.map(&:site_code)
      @plan.warning("#{path}/name", t(:same_name, name:, sites: same.join(", "))) if same.any?
      code = row["site"] || StudySite.next_site_code(@used_codes).tap { @used_codes << _1 }
      to = row["status"]
      if to && to != "pending"
        keys = Status.missing(study: @study, site_id: nil, study_site: nil, from: "pending", to:, checks: row)
        return error("#{path}/status", Status.message(keys, from: "pending", to:)) if keys.any?
      end

      checks = StudySite::CHECKS.to_h { [ _1, row[_1] == true ] }
      @plan.add_change({ "kind" => "add", "row" => i, "site" => code, "institution_code" => row["institution_code"],
                         "name_ja" => name, "name_en" => row.dig("name", "en"), **checks,
                         "timezone" => row["timezone"] || StudySite::DEFAULT_TIMEZONE })
      return unless to && to != "pending"

      @plan.add_change({ "kind" => "status", "row" => i, "site" => code, "id" => nil, "lock_version" => nil,
                         "from" => "pending", "to" => to })
    end

    def names_of(row) = (row["name"] || {}).transform_keys { "name_#{_1}" }

    # 医療機関コード: S で始まる数字は DB が付ける（その施設に DB が付けたコードのままのときだけ書ける）。試験の中で一意
    def institution_ok?(row, path, ss)
      code = row["institution_code"] or return true
      if StudySite::AUTO_INSTITUTION_CODE.match?(code) && !(ss && code == ss.auto_institution_code)
        error("#{path}/institution_code", t(:institution_auto, value: code))
      elsif (other = @by_institution[code]) && other != ss
        error("#{path}/institution_code", t(:institution_taken, value: code, site: other.site_code))
      else
        return true
      end
      false
    end

    # 登録中・登録終了の間は、登録開始の条件の確認の印を外せない（DS-04 4.2。DB も拒否する。終了にする行は除く）
    def checks_kept?(ss, after, to, path)
      return true unless ss.active? && %w[enrolling enrollment_closed].include?(to || ss.status)

      off = Status.required_checks(@study).reject { after[_1] == true }
      off.each { error("#{path}/#{_1}", t(:cannot_uncheck, site: ss.site_code, field: I18n.t("sites.fields.#{_1}"))) }
      off.empty?
    end
  end
end
