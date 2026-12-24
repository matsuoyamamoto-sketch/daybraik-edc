# frozen_string_literal: true

module Exports
  # 出力の依頼（DS-12 7.1。画面だけ）。権限・形式・条件は DB の export_request がもう一度確かめ、監査証跡 export.request を書く。
  # コミットの後に作成のジョブを積む
  #
  #   Exports::Request.call(ctx, study:, kind: "data", formats: ["csv"], options: { "label_lang" => "ja", "encoding" => "utf8",
  #                         "sites" => ["11"] }, include_identifiable: false)   # => Result(value: { id:, number: })
  #
  # 今つくれる種類と形式は KINDS（15-2 はデータの CSV、15-3 はダミーデータの CSV、15-6 は記録の CSV・PDF、15-7 は KRI の CSV。ほかは区切りごとに足す。DS-12 決定 15）。
  # 記録（15-6。2026-12-16 のユーザーの決定）: 種類ごとに画面で見られる権限で依頼できる（DS-12 4.1・9 章）。クエリ・逸脱・署名は
  # 施設を限った付与でもその施設の行だけ出せる（施設は DB の export_request が決める）。監査証跡・アクセスログは監査証跡の画面の
  # 絞り込み（subject・form・item・user・event・from・to）を条件にでき、全体（試験 0。study: 0）は audit.read_global で依頼する。
  # 文字コード（encoding）は CSV を選んだときだけ記録する（PDF だけの依頼には付けない。DB も断る）
  # ダミーデータの数の条件は空なら既定（症例 20・施設 2・欠測 5%）、シード値は空なら乱数で決めて条件に残す（同じデータを作り直せる）。
  # データのカットオフ日（15-4、決定 24）は YYYY-MM-DD（空ならカットオフなし）。入力中のデータ（include_in_progress。決定 28）は
  # 既定で含めない（入力完了のフォームと、log の Visit のフォームの入力完了の行だけ）。含めるときだけ true を記録する
  # required: いつも付ける形式（画面で外せない）。SAS の読込プログラムは CSV を読むので、sas を選んだ依頼には DB の export_request が
  # csv を足して記録する（15-5、DS-12 4.6）
  class Request < ApplicationService
    RECORD_FORMATS = %w[csv pdf].freeze
    KINDS = {
      "data" => { permission: "export.blinded", formats: %w[csv sas], required: "csv", options: %w[label_lang encoding sites cutoff include_in_progress],
                  identifiable: true, sites: true },
      "dummy" => { permission: "export.blinded", formats: %w[csv sas], required: "csv",
                   options: %w[label_lang encoding subjects site_count seed missing_rate] },
      "audit_trail" => { permission: "audit.read", global: "audit.read_global", formats: RECORD_FORMATS,
                         options: %w[label_lang encoding] + Audit::Search::AUDIT_FILTERS, filters: Audit::Search::AUDIT_FILTERS, identifiable: true },
      "access_log" => { permission: "audit.read", global: "audit.read_global", formats: RECORD_FORMATS,
                        options: %w[label_lang encoding] + Audit::Search::ACCESS_FILTERS, filters: Audit::Search::ACCESS_FILTERS },
      "queries" => { permission: "query.read", formats: RECORD_FORMATS, options: %w[label_lang encoding sites], sites: true },
      "deviations" => { permission: "query.read", formats: RECORD_FORMATS, options: %w[label_lang encoding sites], sites: true },
      "signatures" => { permission: "data.view", formats: RECORD_FORMATS, options: %w[label_lang encoding sites], sites: true },
      "release_history" => { permission: "study.read", formats: RECORD_FORMATS, options: %w[label_lang encoding] },
      # KRI（15-7。DS-12 10 章）: CSV だけ。試験全体の kri.read が要る（study_wide。施設を限った付与には種類を出さない。DB も断る）
      "kri" => { permission: "kri.read", formats: %w[csv], required: "csv", options: %w[label_lang encoding sites], sites: true, study_wide: true }
    }.freeze
    RECORDS = %w[audit_trail access_log queries deviations signatures release_history].freeze
    FILTER_MAX = 100
    DUMMY = { "subjects" => [ 20, 1..1000 ], "site_count" => [ 2, 1..20 ], "missing_rate" => [ 5, 0..50 ] }.freeze
    SEED_MAX = 2_147_483_647
    REQUEST_SQL = "SELECT export_request($1, $2, $3, $4::text[], $5::jsonb, $6)"

    # この人が依頼できる種類（画面の種類の選択とサイドバーの「出力」）。施設を限った付与でも、施設を選べる種類は数える。
    # study_wide の種類（KRI）は試験全体の付与だけ
    def self.allowed_kinds(ctx, study_id)
      KINDS.select do |_k, d|
        Access::Policy.allowed?(ctx, d[:permission], study: study_id) && (!d[:study_wide] || study_wide?(ctx, study_id, d[:permission]))
      end.keys
    end

    def self.study_wide?(ctx, study_id, permission)
      check = proc { Sites::Visibility.all_sites?(ctx, study_id, permission) }
      Db::Scope.active? ? check.call : Db::Scope.read(ctx, studies: [ study_id ], &check)
    end

    def initialize(ctx, study:, kind:, formats:, options:, include_identifiable: false)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @global = @study_id.zero?
      @kind = kind.to_s
      @formats = Array(formats).map(&:to_s).compact_blank.uniq
      @options = (options || {}).to_h.transform_keys(&:to_s)
      @identifiable = ActiveModel::Type::Boolean.new.cast(include_identifiable) || false
    end

    private

    def defn
      d = KINDS.fetch(@kind) { raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.kind")) }
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.kind_global")) if @global && !d[:global]

      d
    end

    # 全体（試験 0）は全体の audit.read_global。identifiable の値は試験の出力だけ（DB も断る）
    def authorize!
      return Access::Policy.authorize!(ctx, defn[:global]) if @global

      Access::Policy.authorize!(ctx, defn[:permission], study: @study_id)
      Access::Policy.authorize!(ctx, "export.identifiable", study: @study_id) if @identifiable
    end

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.formats")) if @formats.empty? || (@formats - defn[:formats]).any?

      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.identifiable")) if @identifiable && (!defn[:identifiable] || @global)

      @options = normalized_options
    end

    def normalized_options
      out = {}
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.options")) if (@options.keys - defn[:options]).any?

      out["label_lang"] = pick(@options["label_lang"], Settings::LANGS)
      out["encoding"] = pick(@options["encoding"], Settings::ENCODINGS) if (@formats & %w[csv sas]).any?
      if @kind == "dummy"
        DUMMY.each { |key, (default, range)| out[key] = whole(@options[key], range) || default }
        out["seed"] = whole(@options["seed"], 0..SEED_MAX) || SecureRandom.random_number(SEED_MAX + 1)
      elsif defn[:filters]
        out.merge!(filters)
      elsif defn[:sites]
        sites = Array(@options["sites"]).map(&:to_s).compact_blank.uniq
        out["sites"] = sites if sites.any?
      end
      if @kind == "data"
        cutoff = cutoff_date(@options["cutoff"])
        out["cutoff"] = cutoff if cutoff
        out["include_in_progress"] = true if flag(@options["include_in_progress"])
      end
      out
    end

    # 監査証跡・アクセスログの絞り込み（監査証跡の画面と同じ決まり。Audit::Search.normalize）。空の値は落とす
    def filters
      out = Audit::Search.normalize(@options.slice(*defn[:filters]), defn[:filters])
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.filter", max: FILTER_MAX)) if out.values.any? { _1.length > FILTER_MAX }

      out
    rescue Audit::Search::Invalid => e
      raise ServiceError.new(:INVALID_INPUT, e.message)
    end

    def cutoff_date(value)
      s = value.to_s.unicode_normalize(:nfkc).strip
      return nil if s.empty?

      Date.iso8601(s).iso8601.tap { raise Date::Error unless _1 == s }
    rescue Date::Error
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.cutoff"))
    end

    # 0 以上の整数（空なら nil）。範囲の外・整数でないものは誤り
    def whole(value, range)
      s = value.to_s.unicode_normalize(:nfkc).strip
      return nil if s.empty?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.dummy")) unless s.match?(/\A\d{1,10}\z/) && range.cover?(s.to_i)

      s.to_i
    end

    # 真偽の条件（空・false は false）。ほかの値は誤り
    def flag(value)
      return false if value.nil? || value.to_s.strip.empty?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.options")) unless [ true, false, "true", "false", "1", "0" ].include?(value)

      ActiveModel::Type::Boolean.new.cast(value)
    end

    def pick(value, allowed)
      v = value.to_s.presence || allowed.first
      raise ServiceError.new(:INVALID_INPUT, I18n.t("exports.errors.options")) unless allowed.include?(v)

      v
    end

    def target_study_ids = @global ? [] : [ @study_id ] # 全体は試験を持たない（全体の読み取りの文脈。Db::Scope が権限から決める）
    def audited_by_db? = true

    def perform
      number = "exp_#{ULID.generate}"
      id = ApplicationRecord.lease_connection.select_value(REQUEST_SQL, "Exports",
                                                           [ @study_id, number, @kind, "{#{@formats.join(',')}}", @options.to_json, @identifiable ])
      { id: id.to_i, number: }
    end

    def after_commit(value) = BuildJob.perform_later(@study_id, value[:id])
  end
end
