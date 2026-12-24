# frozen_string_literal: true

module Signatures
  # 責任医師の署名のカード（DS-10 4.1・4.2・7 章。ユーザーの決定 2026-12-09: 症例の詳細のカード＋署名待ちの一覧）。
  # 症例単位の試験は症例の詳細に、フォーム単位の試験は forms のフォームの画面に出す。Db::Scope の中で呼ぶ
  #
  #   Signatures::TargetView.new(ctx:, study_id:, subject:, defn:, cfg:).subject_card          # 症例単位
  #   Signatures::TargetView.new(ctx:, study_id:, subject:, defn:, cfg:).form_card(fi)         # フォーム単位（forms のフォーム）
  #   Signatures::TargetView.new(ctx:, study_id:, subject:, defn:, cfg:).form_list             # フォーム単位の試験の症例の詳細
  #
  # 署名できるかの表示は画面の補助で、決めるのは DB（sig_sign）。blockers は署名できない理由（signatures.blockers.*）
  class TargetView
    include Db::Connection
    include RouteHelpers

    HISTORY_SQL = <<~SQL.squish
      SELECT g.id, g.signer_name, g.signed_at, g.reauth_kind, g.invalidated_at, g.invalidated_reason,
             (SELECT count(*) FROM signatures b WHERE b.study_id = g.study_id AND b.reauth_id = g.reauth_id)::integer AS batch
        FROM signatures g
       WHERE g.study_id = $1 AND g.target_type = $2 AND g.target_id = $3 AND g.meaning = 'responsibility'
       ORDER BY g.signed_at DESC, g.id DESC LIMIT 20
    SQL
    FORMS_SQL = <<~SQL.squish
      SELECT fi.id, ei.id, ei.event_oid, ei.repeat_no, fi.form_oid, fi.entry_status
        FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE fi.study_id = $1 AND ei.subject_id = $2
       ORDER BY ei.event_oid COLLATE "C", ei.repeat_no, fi.form_oid COLLATE "C"
    SQL
    EVENTS_SQL = "SELECT id, event_oid, repeat_no FROM event_instances WHERE study_id = $1 AND subject_id = $2 ORDER BY event_oid, repeat_no"
    QUERIES_SQL = <<~SQL.squish
      SELECT count(*) FROM queries WHERE study_id = $1 AND subject_id = $2 AND ($3::bigint IS NULL OR form_instance_id = $3)
         AND status IN ('open', 'answered')
    SQL
    LOCK_SQL = <<~SQL.squish
      SELECT edc_lock_level($1, $2, $3::bigint),
             EXISTS (SELECT 1 FROM data_locks l JOIN form_instances fi ON fi.study_id = l.study_id AND fi.id = l.form_instance_id
                       JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
                      WHERE l.study_id = $1 AND l.scope = 'form' AND l.level = 'lock' AND l.released_at IS NULL AND ei.subject_id = $2)
    SQL
    FORM_STATES_SQL = <<~SQL.squish
      SELECT fs.form_instance_id, fs.signature_status FROM form_states fs WHERE fs.study_id = $1 AND fs.subject_id = $2
    SQL

    def initialize(ctx:, study_id:, subject:, defn:, cfg:)
      @ctx = ctx
      @study_id = study_id
      @subject = subject
      @defn = defn
      @cfg = cfg
    end

    # 症例単位の署名のカード（症例の詳細）
    def subject_card
      return nil unless @cfg.subject_level?

      forms = recorded_forms
      incomplete = forms.reject { _1[:complete] }
      blockers = []
      blockers << "no_forms" if forms.empty?
      blockers << "incomplete" if incomplete.any?
      card("subject", @subject.id, @subject.subject_no, nil, blockers).merge(
        incomplete: incomplete.map { { label: _1[:label], href: _1[:href] } },
        missing: missing_forms.map { { label: _1 } },
        forms_total: forms.size
      )
    end

    # フォーム単位の署名のカード（フォームの画面。forms にないフォームは nil）
    def form_card(form_instance)
      return nil unless form_instance && @cfg.form_signed?(form_instance.form_oid)

      blockers = form_instance.entry_status == "complete" ? [] : [ "incomplete" ]
      ei = form_instance.event_instance
      ref = "#{@subject.subject_no}/#{ei.event_oid}#{ei.repeat_no > 1 ? "##{ei.repeat_no}" : ''}/#{form_instance.form_oid}"
      card("form_instance", form_instance.id, ref, form_instance.id, blockers).merge(incomplete: [], missing: [], forms_total: 1)
    end

    # フォーム単位の試験の症例の詳細: forms のフォームと署名の状態
    def form_list
      return nil unless @cfg.form_level?

      states = conn.select_rows(FORM_STATES_SQL, "Signatures", [ @study_id, @subject.id ]).to_h { [ _1.to_i, _2 ] }
      rows = recorded_forms.select { @cfg.form_signed?(_1[:form_oid]) }.map do |f|
        { label: f[:label], href: f[:href], status: f[:complete] ? states[f[:id]] || "unsigned" : "incomplete" }
      end
      { forms: rows, form_oids: @cfg.forms }
    end

    private

    def site = @subject.study_site

    def card(target_type, target_id, target_ref, form_instance_id, blockers)
      history = conn.select_rows(HISTORY_SQL, "Signatures", [ @study_id, target_type, target_id ]).map do |id, name, at, kind, inv_at, inv_reason, batch|
        { id: id.to_i, signer_name: name, signed_at: Display.time(at, site.timezone), reauth_kind: kind, valid: inv_at.nil?,
          invalidated_at: Display.time(inv_at, site.timezone), invalidated_reason: inv_reason, batch: batch.to_i }
      end
      current = history.find { _1[:valid] }
      status = current ? "signed" : (history.any? ? "invalidated" : "unsigned")
      level, form_locked = conn.select_rows(LOCK_SQL, "Signatures", [ @study_id, @subject.id, form_instance_id ]).first
      blockers << "signed" if current
      blockers << "locked" if level == "lock" || (target_type == "subject" && form_locked)
      blockers << "site_inactive" unless Queries::Permissions::ENTRY_SITE_STATUSES.include?(site.status)
      permitted = Access::Policy.allowed?(@ctx, "form.sign", study: @study_id, site: site.site_id)
      { target_type:, target_id:, target_ref:, status:, current:, history:,
        meaning: Settings.meaning_text("responsibility"), signer_name: @ctx.actor.display_name,
        open_queries: conn.select_value(QUERIES_SQL, "Signatures", [ @study_id, @subject.id, form_instance_id ]).to_i,
        frozen: level == "freeze", blockers: blockers.uniq, permitted:, can_sign: permitted && blockers.empty? }
    end

    # 症例の記録のあるフォーム（Visit・繰り返し・フォームの順）
    def recorded_forms
      @recorded_forms ||= conn.select_rows(FORMS_SQL, "Signatures", [ @study_id, @subject.id ]).map do |fi, ei, event, repeat, form, status|
        { id: fi.to_i, form_oid: form, complete: status == "complete", label: Display.form_label(@defn, event, repeat, form),
          href: url_helpers.form_entry_path(@study_id, @subject.id, ei.to_i, form) }
      end
    end

    # 開いた Visit で、spec で定義された（使用中の）フォームのうち記録のないもの（署名は止めない。DS-10 4.2 の 1）
    def missing_forms
      return [] unless @defn

      recorded = recorded_forms.map { [ _1[:href] ] }.to_set
      conn.select_rows(EVENTS_SQL, "Signatures", [ @study_id, @subject.id ]).flat_map do |ei, event, repeat|
        @defn.event_forms(event).reject { |_, retired| retired }.filter_map do |form, _|
          href = url_helpers.form_entry_path(@study_id, @subject.id, ei.to_i, form)
          Display.form_label(@defn, event, repeat, form) unless recorded.include?([ href ])
        end
      end
    end
  end
end
