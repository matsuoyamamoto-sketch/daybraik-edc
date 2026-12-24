# frozen_string_literal: true

module Subjects
  # 症例 × Visit の表（DS-05 9 章、URS-DAT-004）。行が症例、列が Visit。1 頁 50 例。施設・状態で絞る。Db::Scope の中で呼ぶ
  #
  #   Subjects::Grid.new(study_id:, defn:, site_ids:, filters: { site:, status:, q: }, page:).call
  #   # => { total:, page:, per_page:, subjects: [{ id:, subject_no:, status:, …, visits: { "SCR" => { status:, repeats:, counts: } } }] }
  #
  # Visit の状態: query（未解決のクエリあり）> complete（すべて完了以上）> empty（値なし）> partial（一部入力）。開いていない Visit は nil。
  # 入力するフォームのない Visit は、割付の Visit なら割付の前は rand_wait（割付待ち）で割付の後は complete、ほかは complete。
  # 群ごとの割付では、症例の群の割付の Visit だけ、2 段目からの割付は症例が待つその段の割付の Visit だけ（Randomization::VisitTargets。
  # DS-09 決定 22・23）
  # （DS-05 9 章。2026-12-15 のユーザーの選択「割付の Visit だけフォームなし可」。予定の印の入力完了と同じ。Subjects::Schedule#done?）
  # 「未入力」は開いた Visit の、spec でそのイベントに定義された（使用中の）フォームのうち記録がないもの（開いていない Visit は数えない）
  # schedule: Visit ごとの予定の印（Subjects::Schedule.mark。開いていない Visit にも出す。DS-05 7.2）
  class Grid
    include Db::Connection

    PER_PAGE = 50
    DONE = %w[complete sdv_done signed frozen locked].freeze
    STATES_SQL = <<~SQL.squish
      SELECT subject_id, event_instance_id, form_oid, display_status FROM (
        SELECT fs.subject_id, fi.event_instance_id, fs.form_oid, fs.display_status
          FROM form_states fs JOIN form_instances fi ON fi.study_id = fs.study_id AND fi.id = fs.form_instance_id
         WHERE fs.study_id = $1 AND fs.subject_id = ANY($2::bigint[])) x
    SQL
    QUERIES_SQL = <<~SQL.squish
      SELECT subject_id, count(*) FROM queries WHERE study_id = $1 AND subject_id = ANY($2::bigint[]) AND status IN ('open', 'answered')
       GROUP BY subject_id
    SQL

    # 症例単位の署名の状態（DS-10。症例単位の署名の試験だけ）: signed・invalidated（要再署名）・unsigned
    SIGNATURES_SQL = <<~SQL.squish
      SELECT target_id, bool_or(invalidated_at IS NULL) FROM signatures
       WHERE study_id = $1 AND target_type = 'subject' AND target_id = ANY($2::bigint[]) AND meaning = 'responsibility'
       GROUP BY target_id
    SQL

    def initialize(study_id:, defn:, site_ids:, filters: {}, page: 1, signatures: false)
      @signatures = signatures
      @study_id = study_id
      @defn = defn
      @site_ids = site_ids
      @filters = filters
      @page = [ page.to_i, 1 ].max
    end

    def call
      rel = scope
      total = rel.count
      subjects = rel.includes(:study_site, :registered_study_site).order(:subject_no).offset((@page - 1) * PER_PAGE).limit(PER_PAGE).to_a
      ids = subjects.map(&:id)
      events = EventInstance.where(study_id: @study_id, subject_id: ids).group_by(&:subject_id)
      states = conn.select_rows(STATES_SQL, "Subjects::Grid", [ @study_id, "{#{ids.join(',')}}" ])
                   .group_by { _1[1].to_i }.transform_values { |rows| rows.to_h { [ _1[2], _1[3] ] } }
      queries = conn.select_rows(QUERIES_SQL, "Subjects::Grid", [ @study_id, "{#{ids.join(',')}}" ]).to_h { [ _1[0].to_i, _1[1].to_i ] }
      sigs = @signatures ? conn.select_rows(SIGNATURES_SQL, "Subjects::Grid", [ @study_id, "{#{ids.join(',')}}" ]).to_h { [ _1[0].to_i, _1[1] ] } : {}
      @rand_targets = Randomization::VisitTargets.new(study_id: @study_id, defn: @defn, subject_ids: ids)
      schedule = Schedule.new(study_id: @study_id, defn: @defn)
      slots = schedule.call(subjects)
      { total:, page: @page, per_page: PER_PAGE, signatures: @signatures,
        subjects: subjects.map do |s|
          row(s, events[s.id] || [], states, queries[s.id] || 0)
            .merge(signature: @signatures ? { true => "signed", false => "invalidated", nil => "unsigned" }[sigs[s.id]] : nil,
                   schedule: marks(schedule, slots[s.id]))
        end }
    end

    private

    def scope
      rel = Subject.where(study_id: @study_id)
      rel = rel.where(study_site_id: StudySite.where(study_id: @study_id, site_id: @site_ids).select(:id)) if @site_ids
      rel = rel.where(study_site_id: @filters[:site]) if @filters[:site].present?
      rel = rel.where(status: @filters[:status]) if @filters[:status].present?
      rel = rel.where("subject_no LIKE ?", "#{Subject.sanitize_sql_like(@filters[:q].to_s.upcase)}%") if @filters[:q].present?
      rel
    end

    def row(subject, instances, states, open_queries)
      { id: subject.id, subject_no: subject.subject_no, status: subject.status, site_code: subject.study_site.site_code,
        registered_site_code: subject.registered_study_site_id == subject.study_site_id ? nil : subject.registered_study_site.site_code,
        enrolled_on: subject.enrolled_on.iso8601, withdrawn: subject.withdrawn?, is_test: subject.is_test, open_queries:,
        visits: instances.group_by(&:event_oid).to_h { |oid, list| [ oid, visit(subject, oid, list, states) ] } }
    end

    def marks(schedule, slots)
      slots.group_by(&:event_oid).filter_map { |oid, list| Schedule.mark(list)&.then { [ oid, schedule.props(_1) ] } }.to_h
    end

    def visit(subject, event_oid, instances, states)
      counts = Hash.new(0)
      instances.each do |ei|
        recorded = states[ei.id] || {}
        expected = @defn.event_forms(event_oid).reject { |_, retired| retired }.map(&:first) | recorded.keys
        expected.each { counts[recorded[_1] || "missing"] += 1 }
      end
      status = counts.empty? ? no_forms_status(subject, event_oid) : visit_status(counts)
      { status:, repeats: instances.size, counts: }
    end

    def no_forms_status(subject, event_oid) = @rand_targets.waiting?(subject.id, event_oid) ? "rand_wait" : "complete"

    def visit_status(counts)
      total = counts.values.sum
      return "query" if counts["query_open"].positive?
      return "complete" if total.positive? && DONE.sum { counts[_1] } == total
      return "empty" if counts["missing"] + counts["not_started"] == total

      "partial"
    end
  end
end
