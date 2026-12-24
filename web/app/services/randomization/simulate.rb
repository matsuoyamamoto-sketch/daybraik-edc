# frozen_string_literal: true

require "digest"
require "securerandom"
require "tmpdir"

module Randomization
  # 割付のシミュレーション（DS-09 11 章、URS-RND-011。2026-12-21 のユーザーの選択）。割付責任者（rand.unblinded_view）が画面で、
  # 版・割付と想定（症例数・施設数・因子の水準の割合・くり返しの回数・シード値）を入れて依頼し、ジョブが R（lib/r_verify/r_simulate.R）で
  # 割付をくり返して、群間のバランスと予測可能性の妥当性レポート（HTML。表と図）を作る。実際の割付・群は使わない（EDC の DB の割付の
  # 記録を読まない）。R は毎回 1 回目のくり返しの割付をリプレイの記録の形で書き出し、レビュー済みの r_verify.R（0.2）で再計算して違いが
  # 0 であることを確かめる（突き合わせの結果は rand_simulations.rule_check とレポート）。報告は FileStore に置き、アーカイブに入る（DS-13）
  #
  #   Randomization::Simulate.page(ctx, study_id:, design:)   # 画面の値（版ごとの因子と水準・依頼の一覧）
  #   Randomization::Simulate.request(ctx, study_id:, rand_id:, version_id:, assumptions:)   # => Result(value: id)。ジョブを積む
  #   Randomization::Simulate.run(study_id, id)               # ジョブ（worker。経路 system）
  #   Randomization::Simulate.report(ctx, study_id:, id:)     # 報告の HTML（なければ nil）
  #
  # 本番の R の実行は r-verify のイメージ（DS-14 6.5。リプレイ検証と同じ）に置き換える。ここでは Rscript を子のプロセスで動かす
  module Simulate
    SCRIPT = Rails.root.join("lib/r_verify/r_simulate.R")
    TIMEOUT = 1800
    LIMITS = { subjects: 2..2000, sites: 1..200, reps: 100..20_000, seed: 1..2_147_483_647 }.freeze
    MAX_WORK = 10_000_000 # 症例数 × くり返しの回数
    DEFAULTS = { subjects: 100, sites: 10, reps: 10_000 }.freeze
    METHODS = %w[permuted_block stratified_block minimization].freeze
    MAX_VERSIONS = 50
    REQUEST_SQL = "SELECT rand_simulation_request($1, $2, $3, $4::jsonb)"
    FINISH_SQL = "SELECT 1 FROM rand_simulation_finish($1, $2, $3, $4, $5, $6)" # 戻り値のない関数（void）
    LIST_SQL = <<~SQL.squish
      SELECT s.id, s.study_version_id, s.assumptions::text AS assumptions, s.status, s.requested_at, s.finished_at, s.rule_check,
             s.report_ref IS NOT NULL AS report, s.error, u.login, u.name_ja, u.name_en
        FROM rand_simulations s JOIN users u ON u.id = s.requested_by
       WHERE s.study_id = $1 AND s.rand_id = $2 ORDER BY s.id DESC LIMIT 200
    SQL
    ROW_SQL = <<~SQL.squish
      SELECT s.*, s.assumptions::text AS assumptions_text, u.login, u.name_ja
        FROM rand_simulations s JOIN users u ON u.id = s.requested_by WHERE s.study_id = $1 AND s.id = $2
    SQL
    DESIGN_SQL = <<~SQL.squish
      SELECT d.design::text FROM study_versions sv CROSS JOIN LATERAL edc_rand_designs(sv.spec_json) d
       WHERE sv.study_id = $1 AND sv.id = $2 AND d.rand_id = $3
    SQL

    module_function

    # 画面の値。版は割付（rand_id）を持つ版だけ（新しい順に 50 まで）。既定は入力に使っている版
    def page(ctx, study_id:, design:)
      Db::Scope.read(ctx, studies: [ study_id ]) do |st|
        current = DataCapture::Definition.current_version(study_id)
        versions = StudyVersion.where(study_id:).order(id: :desc).limit(MAX_VERSIONS).filter_map { version_entry(_1, design.id) }
        labels = versions.to_h { [ _1[:id], _1[:label] ] }
        rows = st.connection.select_all(LIST_SQL, "Randomization", [ study_id, design.id ]).map { list_row(_1, labels) }
        { versions:, current_version_id: versions.any? { _1[:id] == current&.id } ? current.id : versions.first&.id,
          simulations: rows, poll: rows.any? { _1[:status] == "queued" },
          defaults: DEFAULTS.merge(seed: SecureRandom.random_number(LIMITS[:seed].max) + 1),
          limits: LIMITS.transform_values { { min: _1.min, max: _1.max } }.merge(work: MAX_WORK) }
      end
    end

    def request(ctx, study_id:, rand_id:, version_id:, assumptions:)
      Access::Policy.authorize!(ctx, "rand.unblinded_view", study: study_id)
      vid = Integer(version_id.to_s, 10, exception: false) or raise invalid(:version)
      id = Db::Scope.write(ctx, studies: [ study_id ]) do |st|
        version = StudyVersion.find_by(study_id:, id: vid) or raise invalid(:version)
        entry = version_entry(version, rand_id) or raise invalid(:version)
        raise invalid(:list_method) if entry[:list]

        st.connection.select_value(REQUEST_SQL, "Randomization", [ study_id, rand_id, vid, normalize(assumptions, entry).to_json ])
      end
      SimulateJob.perform_later(study_id, id)
      Result.success(id)
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # ジョブ: R を流し、報告を置いて結果を書く。R が報告を作れなければ失敗として残す（R の NG の行）
    def run(study_id, id)
      ctx = RequestContext.system
      input = Db::Scope.read(ctx, studies: [ study_id ]) { |st| load_input(st.connection, study_id, id) }
      return unless input

      output, status, report, result = execute(params(input))
      if report && status&.zero?
        ref = FileStore.put("rand_simulation/#{study_id}", report)
        finish(ctx, study_id, id, rule_check: result.dig("check", "result") || "error", ref:, sha: Digest::SHA256.hexdigest(report))
      else
        finish(ctx, study_id, id, error: failure_text(output, status))
      end
    rescue StandardError => e
      finish(ctx, study_id, id, error: "#{e.class}: #{e.message}") if ctx
      raise
    end

    # 報告の HTML（保存したときの SHA-256 と同じことを確かめる）。完了していなければ nil
    def report(ctx, study_id:, id:)
      Access::Policy.authorize!(ctx, "rand.unblinded_view", study: study_id)
      sid = Integer(id.to_s, 10, exception: false) or return nil
      row = Db::Scope.read(ctx, studies: [ study_id ]) { |st| st.connection.select_one(ROW_SQL, "Randomization", [ study_id, sid ]) }
      return nil unless row && row["status"] == "done"

      bytes = FileStore.read(row["report_ref"])
      raise FileStore::Error, "シミュレーション #{sid} の報告の SHA-256 が記録と違います" unless Digest::SHA256.hexdigest(bytes) == row["report_sha256"]

      bytes
    end

    # ---- 版と因子 ----

    # 割付（rand_id）を持つ版の、画面の値（方式・因子と水準）。持たなければ nil
    def version_entry(version, rand_id)
      defn = DataCapture::Definition.for_version(version)
      d = Design.for(defn, rand_id) or return nil
      factors = METHODS.include?(d.method_code) && d.method_code != "permuted_block" ? d.factors.map { factor_entry(d, _1) } : []
      { id: version.id, label: version.label, kind: version.kind, method: d.method_label, list: !METHODS.include?(d.method_code),
        factors: }
    end

    # 因子の水準（levels があればそのコード、前の段の群の因子はその段の群、選択肢の因子は選択肢のコード）。施設ごとの施設の因子は
    # 水準を持たない（施設数で均等）。水準が分からない因子（自由入力）は levels: nil
    def factor_entry(design, factor)
      item = factor["item"]
      label = design.factor_label(item)
      return { item:, label:, site: true, levels: nil } if item == Design::SITE_FACTOR && !factor["levels"].is_a?(Array)

      { item:, label:, site: false, levels: factor_levels(design, factor, item) }
    end

    def factor_levels(design, factor, item)
      return factor["levels"].map { { code: _1["code"].to_s, label: _1["code"].to_s } } if factor["levels"].is_a?(Array)

      stage = EdcSpec::Randomizations.arm_factor_stage(item)
      if stage
        EdcSpec::Randomizations.arm_list(design.defn.spec, stage).map { { code: _1["code"], label: Design.arm_name(design.defn, _1["code"], stage:) } }
      else
        design.level_codes(item)&.map { { code: _1, label: design.value_label(item, _1) } }
      end
    end

    # 画面の入力（数は文字でも可、割合は因子 → 水準のコード → %）を DB に渡す想定にする。水準は版の設計から（画面の値を信じない）
    def normalize(input, entry)
      a = input.to_h.transform_keys(&:to_s)
      out = LIMITS.keys.to_h { |k| [ k.to_s, integer(a[k.to_s], LIMITS[k], k) ] }
      raise invalid(:work, max: MAX_WORK.to_fs(:delimited)) if out["subjects"] * out["reps"] > MAX_WORK

      percents = a["percents"].respond_to?(:to_h) ? a["percents"].to_h.transform_keys(&:to_s) : {}
      out["factors"] = entry[:factors].map do |f|
        next { "item" => f[:item], "levels" => nil, "percents" => nil } if f[:site]
        raise invalid(:no_levels, item: f[:label]) if f[:levels].blank?

        given = percents[f[:item]].respond_to?(:to_h) ? percents[f[:item]].to_h.transform_keys(&:to_s) : {}
        pcts = f[:levels].map { |l| percent(given[l[:code]], f[:label]) }
        raise invalid(:percent_sum, item: f[:label]) unless pcts.sum == 100

        if f[:item] == Design::SITE_FACTOR && f[:levels].size > out["sites"]
          raise invalid(:site_groups, groups: f[:levels].size)
        end
        { "item" => f[:item], "levels" => f[:levels].map { _1[:code] }, "percents" => pcts.map { _1 == _1.to_i ? _1.to_i : _1.to_f } }
      end
      out
    end

    def integer(value, range, key)
      n = Integer(value.to_s.strip, 10, exception: false)
      raise invalid(key, min: range.min.to_fs(:delimited), max: range.max.to_fs(:delimited)) unless n && range.cover?(n)

      n
    end

    # 0〜100、小数第 1 位まで（BigDecimal で比べ、合計の誤差を出さない）
    def percent(value, label)
      s = value.to_s.strip
      raise invalid(:percent, item: label) unless s.match?(/\A[0-9]{1,3}(\.[0-9])?\z/) && BigDecimal(s) <= 100

      BigDecimal(s)
    end

    def invalid(key, **vars) = ServiceError.new(:INVALID_INPUT, I18n.t("randomization.simulations.errors.#{key}", **vars))

    def list_row(r, labels)
      a = JSON.parse(r["assumptions"])
      { id: r["id"], requested_at: r["requested_at"].iso8601, finished_at: r["finished_at"]&.iso8601,
        requested_by: Localized.person(r["name_ja"], r["name_en"], r["login"]),
        version: labels[r["study_version_id"]] || "##{r['study_version_id']}",
        subjects: a["subjects"], sites: a["sites"], reps: a["reps"], seed: a["seed"],
        status: r["status"], rule_check: r["rule_check"], report: r["report"], error: r["error"] }
    end

    # ---- ジョブ ----

    def load_input(conn, study_id, id)
      row = conn.select_one(ROW_SQL, "Randomization", [ study_id, id ])
      return nil unless row && row["status"] == "queued"

      version = StudyVersion.find_by!(study_id:, id: row["study_version_id"])
      design_text = conn.select_value(DESIGN_SQL, "Randomization", [ study_id, version.id, row["rand_id"] ])
      study = Study.find(study_id)
      design = Design.for(DataCapture::Definition.for_version(version), row["rand_id"])
      { row:, version:, design_text:, study:, design: }
    end

    # R に渡す条件（形式 edc-rand-sim/1）。名前は日本語（レポートは日本語。リプレイ検証の報告と同じ）。p_best・重みは DB の JSON の
    # 文字のまま 10 進で渡す（2 進の小数を通さない）
    def params(input)
      row = input[:row]
      design = input[:design]
      parsed = JSON.parse(input[:design_text], decimal_class: BigDecimal)
      dec = ->(x) { x.is_a?(BigDecimal) ? x.to_s("F") : x&.to_s }
      names = I18n.with_locale(:ja) do
        entry = version_entry(input[:version], row["rand_id"])
        { arms: design.arms.to_h { [ _1["code"], design.arm_name(_1["code"]) ] },
          factors: entry[:factors].map { |f| { label: f[:label], levels: (f[:levels] || []).to_h { [ _1[:code], _1[:label] ] } } } }
      end
      verify_sha = Digest::SHA256.file(Verify::SCRIPT).hexdigest
      {
        format: "edc-rand-sim/1",
        study: { id: input[:study].id, oid: input[:study].oid, name: input[:study].name_ja },
        version: { id: input[:version].id, label: input[:version].label },
        rand: { id: row["rand_id"], label: I18n.with_locale(:ja) { design.label } },
        design_digest: row["design_digest"],
        design_text: input[:design_text],
        decimals: { p_best: dec.call(parsed.dig("minimization", "p_best")),
                    weights: (parsed["factors"] || []).map { dec.call(_1["weight"]) || "1" } },
        names:,
        assumptions: JSON.parse(row["assumptions_text"]),
        run: { id: row["id"], by: "#{row['name_ja']}（#{row['login']}）", at: row["requested_at"].utc.iso8601,
               script_sha256: Digest::SHA256.file(SCRIPT).hexdigest, check_reps: 1 },
        verify: { script: Verify::SCRIPT.to_s, sha256: verify_sha, reviewed: verify_sha == Verify::REVIEWED_SHA256, version: "0.2" }
      }
    end

    # [出力, 終了コード, 報告の HTML, result.json]
    def execute(params)
      Dir.mktmpdir("edc-rand-sim-") do |dir|
        path = File.join(dir, "params.json")
        File.write(path, JSON.generate(params))
        File.chmod(0o600, path)
        output, status = Verify.run_process([ Verify.rscript, SCRIPT.to_s, path, dir ], timeout: TIMEOUT)
        report = File.exist?(File.join(dir, "report.html")) ? File.binread(File.join(dir, "report.html")) : nil
        result = File.exist?(File.join(dir, "result.json")) ? JSON.parse(File.read(File.join(dir, "result.json"))) : {}
        [ output, status, report, result ]
      end
    rescue SystemCallError => e
      [ "NG  [EDC] Rscript を起動できません（#{Verify.rscript}）: #{e.class}: #{e.message}\n", nil, nil, {} ]
    end

    def failure_text(output, status)
      ng = output.to_s.lines.grep(/\ANG  /).join.strip
      text = ng.presence || output.to_s.strip.presence || "R が報告を作りませんでした"
      "#{text}（終了コード #{status.nil? ? '-' : status}）".last(2000)
    end

    def finish(ctx, study_id, id, rule_check: nil, ref: nil, sha: nil, error: nil)
      Db::Scope.write(ctx, studies: [ study_id ]) do |st|
        st.connection.select_value(FINISH_SQL, "Randomization", [ study_id, id, rule_check, ref, sha, error ])
      end
    rescue ActiveRecord::StatementInvalid => e
      raise unless Db::Errors.sqlstate(e) == "55000" # 終わっていれば（二重に流れたジョブ）何もしない
    end
  end
end
