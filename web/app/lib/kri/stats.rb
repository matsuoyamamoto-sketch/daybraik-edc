# frozen_string_literal: true

module Kri
  # 施設ごとの KRI（DS-12 10 章、URS-AI-007）。DB の kri_study_report（kri_site_stats の行と試験の中央値）を読むだけで、画面（KriController）・
  # 出力の CSV（Exports::Records）・MCP の kri_get が同じ値を使う（段階 15 の 15-7）。
  # 基準日は利用者（出力は出力者）のタイムゾーンの今日（出力は抽出時点の日付）、猶予日数は既定の 7 日に固定する
  # （2026-12-17 のユーザーの決定。DS-12 決定 31）。試験全体の kri.read が要る（施設を限った付与は DB が断る）。Db::Scope の中で呼ぶ
  #
  #   stats = Kri::Stats.new(study_id)
  #   stats.rows    # => [{ "study_site_id" => 1, "site_code" => "001", "name_ja" => …, "subjects" => 3, "missing_form_rate" => 0.4, … }]
  #   stats.median  # => { "missing_form_rate" => 0.4, … }（値のある施設がない指標は入らない）
  #   stats.today   # => 基準日（Date）
  class Stats
    # 指標と型（integer・rate（0〜1）・decimal）。並びは画面・CSV の列の順
    METRICS = { "subjects" => "integer", "expected_forms" => "integer", "missing_forms" => "integer", "missing_form_rate" => "rate",
                "data_points" => "integer", "queries" => "integer", "queries_per_100" => "decimal", "answered_queries" => "integer",
                "median_answer_days" => "decimal", "deviations" => "integer", "overdue_visits" => "integer" }.freeze
    # 試験の中央値を出す指標（kri_study_report の median）
    MEDIAN = %w[missing_form_rate queries_per_100 median_answer_days deviations overdue_visits].freeze
    # 小数の桁（DB の丸めと同じ）
    SCALE = { "missing_form_rate" => 3, "queries_per_100" => 2, "median_answer_days" => 1 }.freeze
    GRACE_DAYS = 7

    # 施設ごとの行と中央値を 1 回の集計で読む（大きな試験では集計に 1 秒以上かかるため、分けて 2 回流さない。DS-14 11.1）
    REPORT_SQL = "SELECT sites::text AS sites, median::text AS median FROM kri_study_report($1, NULL, $2)"
    NAMES_SQL = "SELECT id, name_ja, name_en FROM study_sites WHERE study_id = $1"
    # kri_site_stats の基準日と同じ式（同じトランザクションなら同じ日）
    TODAY_SQL = "SELECT (now() AT TIME ZONE coalesce(edc_ctx('tz'), 'Asia/Tokyo'))::date::text"

    # CSV の値（DB と同じ桁。中央値の数は 1.5 のように半端になることがある）
    def self.text(key, value)
      return nil if value.nil?
      return format("%.#{SCALE[key]}f", value) if SCALE[key]

      value.to_f == value.to_i ? value.to_i.to_s : value.to_s
    end

    def initialize(study_id, conn: ApplicationRecord.lease_connection)
      @study_id = study_id
      @conn = conn
    end

    def rows
      @rows ||= begin
        names = @conn.select_all(NAMES_SQL, "Kri::Stats", [ @study_id ]).to_a.index_by { _1["id"].to_i }
        report["sites"].map do |r|
          base = r.slice("study_site_id", "site_code").merge(names.fetch(r["study_site_id"]).slice("name_ja", "name_en"))
          METRICS.each_with_object(base) { |(key, type), out| out[key] = cast(r[key], type) }
        end
      end
    end

    def median
      @median ||= MEDIAN.each_with_object({}) { |key, out| out[key] = report["median"][key] unless report["median"][key].nil? }
    end

    def today = @today ||= Date.iso8601(@conn.select_value(TODAY_SQL, "Kri::Stats"))

    private

    def report = @report ||= @conn.select_one(REPORT_SQL, "Kri::Stats", [ @study_id, GRACE_DAYS ]).transform_values { JSON.parse(_1) }

    def cast(value, type)
      return nil if value.nil?

      type == "integer" ? Integer(value.to_s) : Float(value.to_s)
    end
  end
end
