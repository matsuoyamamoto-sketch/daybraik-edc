# frozen_string_literal: true

module Randomization
  # 症例の詳細の割付の欄（DS-09 12 章。ユーザーの決定 14: 割付の Visit のカードの中）。Db::Scope の中で呼ぶ。
  #   割付前: 前提条件（DS-09 4.3）の一覧と因子の値・水準。判定は rand_allocate と同じ順・同じ値の選び方で読むが、
  #           画面の表示のためで、割り付けるときは DB が確かめ直す（ここの結果では割り付けない）
  #   割付後: 割付番号・割付日・割付時の因子（群は出さない。非盲検試験だけ rand_open_arm で群）、緊急キーオープンの記録
  #   群ごとの割付（DS-09 決定 22）: 症例の群の項目の値（edc_subject_rand_target。割付と同じ選び方）でその群の割付の欄を出す。
  #           群が決まらない（入力完了でない）ときは群の項目の確かめだけ、割付のない群は「割付なし」と決まった群を出す
  #   同じ症例の再割付（DS-09 決定 23）: 割り付けた段ごとの欄と、次の段（edc_subject_rand_next）の欄。次の段の欄は対象か
  #           （対象・入力待ち・対象でない・2 つ以上に当たる）だけを出し、対象でない理由と前の段の群は出さない（盲検）。
  #           治療終了の後・次の段がない症例には次の段の欄を出さない。緊急キーオープン（すべての段を開く）は 1 段目の欄に出す
  #
  #   Randomization::SubjectView.new(ctx:, study:, subject:, defn:).call   # => [Hash, ...]（段の順。割付のない試験は []）
  class SubjectView
    include Rails.application.routes.url_helpers
    include Db::Connection

    LATEST_FORM_SQL = <<~SQL.squish
      SELECT fi.id, fi.entry_status, fi.event_instance_id
        FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE fi.study_id = $1 AND ei.subject_id = $2 AND fi.form_oid = $3
       ORDER BY (fi.event_instance_id IS NOT DISTINCT FROM $4::bigint) DESC, fi.id DESC LIMIT 1
    SQL
    VALUE_SQL = <<~SQL.squish
      SELECT d.value, d.state
        FROM item_data d JOIN item_group_rows gr ON gr.study_id = d.study_id AND gr.form_instance_id = d.form_instance_id
                                                AND gr.group_oid = d.group_oid AND gr.row_no = d.row_no
       WHERE d.study_id = $1 AND d.form_instance_id = $2 AND d.group_oid = $3 AND d.row_no = 1 AND d.item_oid = $4
         AND gr.removed_at IS NULL
    SQL
    TRIGGER_SQL = <<~SQL.squish
      SELECT id FROM event_instances WHERE study_id = $1 AND subject_id = $2 AND event_oid = $3 ORDER BY repeat_no LIMIT 1
    SQL
    ALLOCATION_SQL = <<~SQL.squish
      SELECT a.allocation_no, a.seq, a.allocated_on, a.allocated_at, a.stratum, a.factors, a.rand_id, a.cohort ->> 'value' AS cohort,
             a.stage, u.name_ja, u.name_en, u.login
        FROM allocations a JOIN users u ON u.id = a.allocated_by WHERE a.study_id = $1 AND a.subject_id = $2 ORDER BY a.stage
    SQL
    TARGET_SQL = "SELECT kind, rand_id, cohort FROM edc_subject_rand_target($1, $2)"
    NEXT_SQL = "SELECT stage, kind, rand_id, pending_item FROM edc_subject_rand_next($1, $2)"
    # 次の段（2 段目から）の欄を出す種類（none は出さない）
    NEXT_KINDS = %w[design pending not_target ambiguous].freeze
    UNBLINDINGS_SQL = <<~SQL.squish
      SELECT e.unblinded_at, e.reason, u.name_ja, u.name_en, u.login
        FROM unblinding_events e JOIN users u ON u.id = e.unblinded_by
       WHERE e.study_id = $1 AND e.subject_id = $2 ORDER BY e.id
    SQL

    def initialize(ctx:, study:, subject:, defn:)
      @ctx = ctx
      @study = study
      @subject = subject
      @defn = defn
      @designs = Design.all(defn)
    end

    def call
      return [] if @designs.empty?

      rows = conn.select_all(ALLOCATION_SQL, "Randomization", [ @study.id, @subject.id ]).to_a
      return [ panel(1, rand_target, nil) ] if rows.empty?

      arms = @study.blinding == "open" ? open_arms : {}
      panels = rows.map do |row|
        panel(row["stage"].to_i, { "kind" => "design", "rand_id" => row["rand_id"], "cohort" => row["cohort"] }, row, arms[row["stage"].to_i])
      end
      nxt = conn.select_one(NEXT_SQL, "Randomization", [ @study.id, @subject.id ])
      panels << panel(nxt["stage"].to_i, nxt, nil) if nxt && nxt["stage"].to_i > 1 && NEXT_KINDS.include?(nxt["kind"])
      panels
    end

    private

    # 1 つの段の欄。target は症例に当たる割付（kind・rand_id・cohort。2 段目からは pending_item も）、row は割付の記録（割付前は nil）
    def panel(stage, target, row, arm = nil)
      @design = target["kind"] == "design" ? Design.for(@defn, target["rand_id"]) : nil
      allocation = row && @design && allocation_props(row)
      first = stage == 1
      {
        stage:,
        trigger_event: (@design || @designs.find { _1.stage == stage } || @designs.first).trigger_event,
        method: @design&.method_label,
        design: @design&.label,
        cohort: target["cohort"] && Design.cohort_name(@defn, target["cohort"]),
        unrandomized: target["kind"] == "unrandomized" ? unrandomized(target["cohort"]) : nil,
        target: !first && %w[not_target ambiguous].include?(target["kind"]) ? { kind: target["kind"] } : nil,
        allocation:,
        arm: allocation && arm ? { code: arm, name: Design.arm_name(@defn, arm, stage:) } : nil,
        readiness: allocation || %w[unrandomized not_target ambiguous].include?(target["kind"]) ? nil : readiness(stage, target["pending_item"]),
        unblindings: allocation && first ? unblindings : [],
        can: { allocate: allocation.nil? && @design.present? && !@subject.is_test && allowed?("rand.allocate"),
               unblind: !allocation.nil? && first && allowed?("rand.emergency_unblind") },
        multi_stage: @designs.any? { _1.stage > 1 },
        urls: { allocate: randomize_subject_path(@study.id, @subject.id), unblind: emergency_unblind_subject_path(@study.id, @subject.id) }
      }
    end

    def allowed?(permission) = Access::Policy.allowed?(@ctx, permission, study: @study.id, site: @subject.study_site.site_id)

    # 症例に当たる割付（DB の edc_subject_rand_target。割付が 1 つの試験は DB を読まない）
    def rand_target
      return { "kind" => "design", "rand_id" => @designs.first.id, "cohort" => nil } unless Design.cohorts?(@defn)

      conn.select_one(TARGET_SQL, "Randomization", [ @study.id, @subject.id ]) || { "kind" => "pending" }
    end

    # 割付のない群（決まった群は spec の fixed_arms。群は CRF の値のため盲検でも出す）
    def unrandomized(cohort)
      fixed = EdcSpec::Randomizations.fixed_arm(@defn.spec, cohort)
      { fixed_arm: fixed && "#{fixed['code']} #{DataCapture::Presenter.text(fixed['name']) || fixed['code']}" }
    end

    def allocation_props(row)
      factors = row["factors"].is_a?(String) ? JSON.parse(row["factors"]) : row["factors"]
      { allocation_no: row["allocation_no"], seq: row["seq"], allocated_on: row["allocated_on"].to_s,
        allocated_at: row["allocated_at"].iso8601, allocated_by: Localized.person(row["name_ja"], row["name_en"], row["login"]),
        stratum: row["stratum"],
        factors: factors.map do |f|
          { item: f["item"], label: @design.factor_label(f["item"]), value: @design.value_label(f["item"], f["value"]), level: f["level"] }
        end }
    end

    # 非盲検試験の段ごとの群（DB が盲検試験・MCP を拒む。DS-09 決定 13）。{ 段 => 群のコード }
    def open_arms
      conn.select_rows("SELECT out_stage, out_arm FROM rand_open_arm($1, $2)", "Randomization", [ @study.id, @subject.id ]).to_h { [ _1.to_i, _2 ] }
    end

    def unblindings
      conn.select_rows(UNBLINDINGS_SQL, "Randomization", [ @study.id, @subject.id ]).map do |at, reason, ja, en, login|
        { at: at.iso8601, reason:, by: Localized.person(ja, en, login) }
      end
    end

    # 前提条件（rand_allocate の 3〜5 の順）。群が決まらない症例は、群の項目と症例・施設の確かめだけ。2 段目からは割付済みの症例で、
    # 対象の条件の項目（入力待ちのときはその項目。決定 23）の確かめ
    def readiness(stage = 1, pending_item = nil)
      checks = []
      checks << check("test_subject", !@subject.is_test) if @subject.is_test
      status = I18n.t("subjects.statuses.#{@subject.status}")
      checks << (stage == 1 ? check("status", @subject.status == "enrolled", status:) : check("status_stage", @subject.status == "randomized", status:))
      site_ok = conn.select_value("SELECT study_site_allows($1, 'entry')", "Randomization", [ @subject.study_site_id ])
      checks << check("site", site_ok == true)
      if stage == 1 && Design.cohorts?(@defn)
        item = EdcSpec::Randomizations.cohort_item(@defn.spec)
        checks << check("cohort", !@design.nil?, item: @designs.first.factor_label(item), href: @design ? nil : cohort_href(item))
      elsif stage > 1
        checks << (@design ? check("target", true, stage:) : check("target", false, stage:, item: item_label(pending_item), href: cohort_href(pending_item)))
      end
      return { ready: false, checks:, factors: [] } unless @design

      trigger_ei = conn.select_value(TRIGGER_SQL, "Randomization", [ @study.id, @subject.id, @design.trigger_event ])
      if (form = @design.eligibility_form)
        fi = latest_form(form, nil)
        checks << check("eligibility", fi&.dig("entry_status") == "complete", form: @design.form_name(form), href: fi && form_href(fi, form))
      end
      checks << check("trigger", !trigger_ei.nil?, event: event_name(@design.trigger_event))
      factors = @design.factors.map { factor_state(_1, trigger_ei) }
      factors.each do |f|
        checks << check("factor", f[:ok], factor: f[:label], problem: f[:problem] && I18n.t("randomization.readiness.problems.#{f[:problem]}"),
                                          href: f[:href])
      end
      { ready: checks.all? { _1[:ok] }, checks:, factors: factors.map { _1.except(:problem, :href) } }
    end

    def check(key, ok, href: nil, **vars)
      { key:, ok:, label: I18n.t("randomization.readiness.#{key}#{ok ? '' : '_ng'}", **vars), href: }
    end

    def event_name(oid) = DataCapture::Presenter.text(@defn.event(oid)&.dig("name")) || oid

    def latest_form(form_oid, trigger_ei) = conn.select_one(LATEST_FORM_SQL, "Randomization", [ @study.id, @subject.id, form_oid, trigger_ei ])

    def form_href(fi, form_oid) = form_entry_path(@study.id, @subject.id, fi["event_instance_id"], form_oid)

    def item_label(item)
      form_oid, item_oid = item.to_s.split(".", 2)
      DataCapture::Presenter.text(@defn.item(form_oid, item_oid)&.spec&.dig("label")) || item
    end

    def cohort_href(item)
      form_oid = item.to_s.split(".", 2).first
      fi = latest_form(form_oid, nil)
      fi && form_href(fi, form_oid)
    end

    # 因子の値と水準（rand_allocate の 5）
    def factor_state(factor, trigger_ei)
      item = factor["item"]
      base = { item:, label: @design.factor_label(item) }
      value = nil
      href = nil
      if EdcSpec::Randomizations.arm_factor_stage(item)
        # 前の段の群（DB が割付で読む。盲検の人には値・水準を出さない。決定 23）
        return base.merge(ok: true, value: nil, level: nil)
      elsif item == Design::SITE_FACTOR
        value = @subject.study_site.site_code
      else
        form_oid, item_oid = item.split(".", 2)
        fi = latest_form(form_oid, trigger_ei)
        return base.merge(ok: false, problem: "no_form", value: nil, level: nil) unless fi

        href = form_href(fi, form_oid)
        return base.merge(ok: false, problem: "not_complete", value: nil, level: nil, href:) unless fi["entry_status"] == "complete"

        group = @defn.item(form_oid, item_oid)&.group_oid
        row = group && conn.select_one(VALUE_SQL, "Randomization", [ @study.id, fi["id"], group, item_oid ])
        return base.merge(ok: false, problem: "no_value", value: nil, level: nil, href:) unless row && row["state"] == "value" && row["value"]

        value = row["value"]
      end
      level = conn.select_value("SELECT edc_rand_level($1::jsonb, $2)", "Randomization", [ factor.to_json, value ])
      base.merge(ok: !level.nil?, problem: level ? nil : "no_level", value: @design.value_label(item, value), level:, href:)
    end
  end
end
