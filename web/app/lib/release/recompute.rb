# frozen_string_literal: true

module Release
  # 自動計算のやり直し（DS-11 8.3。ユーザーの決定 2026-12-11: 移行の後と、フリーズ・ロックの解除の後にシステムが自動で行う）。
  # フォームごとに 1 トランザクションで、経路 system・入力者 system・理由つきで、自動計算の項目（derivation）の値だけを書く
  # （DB は経路 system に source = derived の自動計算の項目の値だけを許す。05_subjects.sql の item_data_before_write）。
  #
  # - フリーズ・ロック中のフォームは飛ばす（held。決定 3。DB の edc_lock_guard も拒否する）
  # - 計算の結果と保存済みの値が同じものは書かない（何度流しても同じ）
  # - 保存済みの値が入力（source = entry）のものは書き換えない（人の入力をシステムが変えない。次に画面で保存したときに計算される）
  # - 行のない値は作らない（行を作るのは画面の保存だけ）。非表示の項目は飛ばす（画面の保存と同じ）
  # - 書いたらそのフォームのエディットチェックを同じトランザクションで評価する（画面の保存と同じ。Checks::Engine.after_save）
  #
  #   Release::Recompute.forms(study_id:, form_instance_ids:, reason:)   # => Summary
  module Recompute
    Summary = Data.define(:forms, :changed_forms, :cells, :held, :skipped_entry) do
      def self.zero = new(forms: 0, changed_forms: 0, cells: 0, held: [], skipped_entry: 0)

      def +(other)
        Summary.new(forms: forms + other.forms, changed_forms: changed_forms + other.changed_forms, cells: cells + other.cells,
                    held: held + other.held, skipped_entry: skipped_entry + other.skipped_entry)
      end
    end

    FORM_SQL = <<~SQL.squish
      SELECT fi.event_instance_id, fi.form_oid, edc_lock_level(fi.study_id, ei.subject_id, fi.id)
        FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE fi.study_id = $1 AND fi.id = $2 FOR UPDATE OF fi
    SQL
    UPDATE_SQL = <<~SQL.squish
      UPDATE item_data SET value = $1, value_num = $2::numeric, value_date_lo = $3, value_date_hi = $4, state = 'value', source = 'derived',
                           updated_by = $5
       WHERE study_id = $6 AND form_instance_id = $7 AND group_oid = $8 AND row_no = $9 AND item_oid = $10 RETURNING id
    SQL
    INSERT_SQL = <<~SQL.squish
      INSERT INTO item_data (value, value_num, value_date_lo, value_date_hi, state, source, entered_by, updated_by, study_id,
                             form_instance_id, group_oid, row_no, item_oid)
      VALUES ($1, $2::numeric, $3, $4, 'value', 'derived', $5, $5, $6, $7, $8, $9, $10) RETURNING id
    SQL
    WRITABLE_SOURCES = %w[derived test_data].freeze

    module_function

    def forms(study_id:, form_instance_ids:, reason:)
      ctx = RequestContext.system
      form_instance_ids.uniq.sort.sum(Summary.zero) do |id|
        Db::Scope.write(ctx, studies: [ study_id ]) { form(ctx, study_id, id, reason) }
      end
    end

    # 自動計算の項目があるフォームの OID（その版の定義）
    def derived_oids(defn) = (defn.spec["forms"] || []).filter_map { |f| f["oid"] if defn.items_of(f["oid"]).any? { _1.derivation && !_1.retired? } }

    def form(ctx, study_id, id, reason)
      conn = ApplicationRecord.lease_connection
      event_instance_id, form_oid, level = conn.select_rows(FORM_SQL, "Release", [ study_id, id ]).first
      return Summary.zero unless form_oid
      return Summary.new(forms: 1, changed_forms: 0, cells: 0, held: [ id ], skipped_entry: 0) if level

      state = DataCapture::FormState.load(study_id:, event_instance_id:, form_oid:) or return Summary.zero
      writes, skipped = changes(state)
      return Summary.new(forms: 1, changed_forms: 0, cells: 0, held: [], skipped_entry: skipped) if writes.empty?

      conn.select_value("SELECT set_config('app.reason', $1, true)", "Release", [ reason ])
      writes.each do |w|
        d = w[:value]
        params = [ d&.value, d&.num&.to_s("F"), d&.lo, d&.hi, ctx.actor.id, study_id, id, w[:group], w[:row_no], w[:item] ]
        conn.select_value(w[:insert] ? INSERT_SQL : UPDATE_SQL, "Release", params)
      end
      conn.select_value("SELECT set_config('app.reason', '', true)", "Release")
      Checks::Engine.after_save(study_id:, subject: state.subject, form_oid:, changed: writes.map { "#{form_oid}.#{_1[:item]}" }.uniq,
                                completed: false)
      Summary.new(forms: 1, changed_forms: 1, cells: writes.size, held: [], skipped_entry: skipped)
    end

    # 書く値（計算の結果が保存済みの値と違う自動計算の項目）と、入力の値のため飛ばした数
    def changes(state)
      defn = state.defn
      items = defn.items_of(state.form_oid).select { _1.derivation && !_1.retired? }
      return [ [], 0 ] if items.empty?

      logic = DataCapture::Logic.evaluate(defn:, form_oid: state.form_oid, rows: state.live_rows, context: state.context)
      writes = []
      skipped = 0
      items.each do |item|
        (state.rows[item.group_oid] || []).each do |row|
          next if row[:removed] || (!item.repeating && row[:row_no] != 1)

          key = DataCapture::Logic.cell_key(item.group_oid, row[:row_no], item.oid)
          next if logic.hidden?(key)

          d = logic.derived[key]
          stored = row[:values][item.oid]
          next if stored.nil? && d.nil?
          next if stored && stored[:value] == d&.value && stored[:state] == "value"

          if stored && !WRITABLE_SOURCES.include?(stored[:source])
            skipped += 1
            next
          end
          writes << { group: item.group_oid, row_no: row[:row_no], item: item.oid, value: d, insert: stored.nil? }
        end
      end
      [ writes, skipped ]
    end
  end
end
