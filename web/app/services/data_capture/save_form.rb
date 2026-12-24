# frozen_string_literal: true

module DataCapture
  # フォームの保存（DS-05 6 章、6.1〜6.3）。画面で人が行う。MCP からの入力は UAT のテストデータだけ（DS-05 11 章。
  # DataCapture::TestData::Apply が同じトランザクションの中で call_in_scope を test_data: true で呼ぶ）
  #
  #   DataCapture::SaveForm.call(ctx, study:, event_instance:, form_oid:, lock_version:, rows:, removals: [],
  #                              complete: false, confirm_reopen: false, row: nil)
  #   DataCapture::SaveForm.call_in_scope(ctx, …, test_data: true)   # 権限は試験の uat.test、テスト症例だけ
  #   rows     … { "GROUP" => [{ "row_no" => 1, "values" => { "ITEM" => { "value" => "…" | [...], "not_done" => false, "reason" => "…" } } },
  #                            { "key" => "n1", "values" => { … } }] }   … 新しい行は row_no の代わりに key（画面の仮の名前）
  #   removals … [{ "group" => "AE", "row_no" => 2, "reason" => "…" }]   … 理由は入力完了にした後の行だけ要る（DS-05 決定 13）
  #   row      … 行ごとに入力完了にするフォーム（log の Visit のフォーム。DS-05 決定 12）の 1 行だけの保存: { "group" => "AE_MAIN", "row_no" => 2 }
  #               か新しい行の { "group" => …, "key" => "n1" }。rows はその行だけ、removals は空。complete・confirm_reopen はその行に効く
  #   => Result(value: { form_instance:, changed: 件数, checks: Checks::Reconcile::Counts, row_no: 保存した行（row のとき）,
  #                      completed_now: この保存で入力完了にしたか, row_status: 保存した行の後の状態（row のとき） })。入力の誤りは INVALID_INPUT で details[:errors]（キーは「グループ.行.項目」、
  #      理由は「…:reason」、行の削除は「グループ.行:remove」、全体は「form」）
  #
  # 1. 権限（その症例の今の施設の data.entry）、lock_version（他の人が先に保存したら STALE_OBJECT）
  # 2. 正規化・検証（Normalize）。エラーがあれば何も保存しない
  # 3. show_if: 非表示になった項目に値が残っていれば、消すよう求める（自動では消さない）
  # 4. derivation の計算（source = derived。保存済みの値が変われば理由は「自動計算」）
  # 5. 変わった値だけ書く。フォーム（行ごとのフォームの繰り返しの行は行）を一度でも入力完了にしていれば、保存済みの値を変える・消す・
  #    未実施にするときは項目ごとの理由が必須（app.reason。DB も拒否する）。一時保存の間は要らない。入力必須の項目を未実施にする
  #    ときは、一時保存でも新しく付けるときも理由が要る（DS-05 決定 13、6.2）。行の削除の理由も入力完了にした後だけ要る
  # 6. 値の監査証跡は DB のトリガ、フォームの作成・完了・取り消しと行の削除はアプリが書く
  # 7. エディットチェックを同じトランザクションで評価し、判定を記録する（入力完了なら fail をシステムクエリに。DS-06 5・6 章）
  # 入力完了（complete: true）は表示中の必須項目がすべて値か未実施のときだけ。完了後の修正で必須が空になるときは
  # confirm_reopen: true で入力中に戻す（なければ STATE_CONFLICT と details[:confirm_reopen]）
  # 行ごとに入力完了にするフォームは、入力完了と入力中に戻すことを行ごとに行い（item_group_rows.entry_status。監査証跡は DB の
  # item_group_row.complete・reopen）、フォームの状態は DB が行から決める（すべての行が入力完了のときだけ入力完了。edc_form_rows_sync）。
  # row がなければすべての行（UAT のテストデータ・開発のデータ）
  class SaveForm < ApplicationService
    include Db::Connection

    REASON_MIN = 2

    # 別のサービスのトランザクション（Db::Scope.write）の中で保存する。監査証跡はそのサービスの Audit.flush! が書く
    def self.call_in_scope(ctx, **args)
      scope = Db::Scope.current
      raise ArgumentError, "SaveForm.call_in_scope は Db::Scope.write の中で呼びます" if scope.nil? || scope.read_only

      new(ctx, **args).send(:perform)
    end

    def initialize(ctx, study:, event_instance:, form_oid:, lock_version:, rows:, removals: [], complete: false, confirm_reopen: false,
                   row: nil, test_data: false)
      super(ctx)
      @test_data = test_data == true
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @event_instance_id = Integer(event_instance.respond_to?(:id) ? event_instance.id : event_instance, exception: false)
      @form_oid = form_oid.to_s
      @lock_version = lock_version.presence && Integer(lock_version.to_s, exception: false)
      @rows_in = rows.respond_to?(:to_unsafe_h) ? rows.to_unsafe_h : (rows || {}).to_h
      @removals_in = Array(removals).map { _1.respond_to?(:to_unsafe_h) ? _1.to_unsafe_h : _1.to_h }
      @complete = complete == true || complete.to_s == "true"
      @confirm_reopen = confirm_reopen == true || confirm_reopen.to_s == "true"
      @row_in = row.presence && (row.respond_to?(:to_unsafe_h) ? row.to_unsafe_h : row.to_h).transform_keys(&:to_s)
      @errors = {}
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = nil # 施設は症例の今の施設で決まるため、perform の中で確かめる
    def audited_by_db? = true

    def perform
      lock_form! # 読み込みの前に行ロック（読んだ値が保存の時点の値であること）
      @state = FormState.load(study_id: @study_id, event_instance_id: @event_instance_id, form_oid: @form_oid) or raise ServiceError.new(:NOT_FOUND)
      @defn = @state.defn
      authorize_entry!
      check_version!
      check_row_input!
      merged = merge_rows
      target = target_row(merged)
      apply_removals(merged)
      @logic = Logic.evaluate(defn: @defn, form_oid: @form_oid, rows: live(merged), context: @state.context)
      apply_logic(merged)
      writes = changes(merged)
      status, row_statuses = @state.row_level? ? [ nil, next_row_statuses(merged, target) ] : [ next_status(merged), [] ]
      raise ServiceError.new(:INVALID_INPUT, I18n.t("data_capture.errors.summary", count: @errors.size), { errors: @errors }) if @errors.any?

      if writes.empty? && @removals.empty? && status.nil? && row_statuses.empty? && @state.form_instance
        return { form_instance: @state.form_instance, changed: 0, row_no: target&.dig(1, :row_no), completed_now: false,
                 row_status: target&.dig(1, :entry_status) }
      end

      fi = @state.form_instance || create_form_instance!
      write_rows!(fi, merged)
      write_removals!(fi)
      writes.each { write_cell!(fi, _1) }
      write_row_statuses!(fi, row_statuses)
      finish_form!(fi, status)
      conn.select_value("SELECT set_config('app.reason', '', true)", "DataCapture")
      completed_now = status == "complete" || row_statuses.any? { _1[2] == "complete" }
      checks = run_checks(writes, completed_now)
      { form_instance: FormInstance.find_by!(study_id: @study_id, id: fi.id), changed: writes.size, checks:,
        row_no: target&.dig(1, :row_no), completed_now:, row_status: target && row_status_after(target, row_statuses) }
    end

    # エディットチェック（DS-06 5 章）: 変わった項目（自動計算・行の削除を含む）を参照する・対象にするチェックと、このフォームが対象の
    # チェックを、同じトランザクションで評価する。入力完了にしたときは fail をシステムクエリにする（DS-06 決定 1）
    def run_checks(writes, completed)
      changed = writes.map { "#{@form_oid}.#{_1[:item]}" }
      @removals.each { |r| changed.concat(@defn.items_of(@form_oid).select { _1.group_oid == r[:group] }.map(&:key)) }
      Checks::Engine.after_save(study_id: @study_id, subject: @state.subject, form_oid: @form_oid, changed: changed.uniq, completed:)
    end

    # ------------------------------------------------------------ 行ごとの保存（DS-05 決定 12）
    # row があるとき: 行ごとに入力完了にするフォームで、rows はその行だけ、removals は空
    def check_row_input!
      return unless @row_in

      g = @row_in["group"].to_s
      ok = @state.row_level? && @defn.form(@form_oid)["item_groups"].any? { _1["oid"] == g && _1["repeating"] == true } &&
           (@row_in["row_no"].present? || @row_in["key"].present?) && @removals_in.empty? &&
           @rows_in.all? { |grp, list| grp == g && Array(list).all? { same_row?(_1) } }
      raise ServiceError.new(:INVALID_INPUT, I18n.t("data_capture.errors.row_mode"), { errors: { "form" => I18n.t("data_capture.errors.row_mode") } }) unless ok
    end

    def same_row?(r)
      r = r.respond_to?(:to_unsafe_h) ? r.to_unsafe_h : r.to_h
      @row_in["row_no"].present? ? r["row_no"].to_s == @row_in["row_no"].to_s : r["row_no"].blank? && r["key"].to_s == @row_in["key"].to_s
    end

    # 保存する行 [グループ, 行]（row がなければ nil）。新しい行で値がなければ保存しない
    def target_row(merged)
      return nil unless @row_in

      g = @row_in["group"].to_s
      row = if @row_in["row_no"].present?
              merged[g].find { !_1[:new] && _1[:row_no] == @row_in["row_no"].to_i }
      else
              merged[g].find { _1[:new] && _1[:id] == @row_in["key"].to_s }
      end
      if row.nil?
        @errors["form"] = I18n.t(@row_in["row_no"].present? ? "data_capture.errors.unknown_row" : "data_capture.errors.row_empty", group: g)
      elsif row[:removed]
        @errors["form"] = I18n.t("data_capture.errors.row_removed")
      end
      row && [ g, row ]
    end

    # 行の新しい状態 [[グループ, 行, "complete" | "in_progress"]]。row があればその行、なければ削除していないすべての行
    def next_row_statuses(merged, target)
      targets = if target
                  [ target ]
      else
                  merged.select { |g, _| @defn.form(@form_oid)["item_groups"].any? { _1["oid"] == g && _1["repeating"] == true } }
                        .flat_map { |g, list| list.reject { _1[:removed] }.map { [ g, _1 ] } }
      end
      @errors["form"] ||= I18n.t("data_capture.errors.no_rows") if @complete && targets.empty?
      missing = missing_required(merged)
      reopen = []
      out = targets.filter_map do |g, row|
        row_missing = missing.select { _1.start_with?("#{g}.#{row[:id]}.") }
        if @complete && row[:entry_status] != "complete"
          row_missing.each { @errors[_1] ||= I18n.t("data_capture.errors.required") }
          [ g, row, "complete" ]
        elsif row[:entry_status] == "complete" && row_missing.any?
          reopen.concat(row_missing)
          [ g, row, "in_progress" ]
        end
      end
      if reopen.any? && !@confirm_reopen
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("data_capture.errors.confirm_reopen_row"), { confirm_reopen: true, missing: reopen })
      end

      out
    end

    # 保存した行の後の状態（変えなければ前の状態。新しい行は入力中で作る）
    def row_status_after(target, row_statuses)
      row_statuses.find { _1[1].equal?(target[1]) }&.dig(2) || target[1][:entry_status] || "in_progress"
    end

    # 行の入力完了・取り消し（DB が行と、行から決めたフォームの状態の監査証跡を書く。取り消しの理由は app.reason）
    def write_row_statuses!(fi, list)
      list.each do |g, row, st|
        reason = st == "in_progress" ? I18n.t("data_capture.auto_reopen_reason") : ""
        conn.select_value("SELECT set_config('app.reason', $1, true)", "DataCapture", [ reason ])
        conn.select_value(<<~SQL.squish, "DataCapture", [ st, @study_id, fi.id, g, row[:row_no] ])
          UPDATE item_group_rows SET entry_status = $1
           WHERE study_id = $2 AND form_instance_id = $3 AND group_oid = $4 AND row_no = $5 AND removed_at IS NULL RETURNING id
        SQL
      end
    end

    # 画面: その症例の今の施設の data.entry。UAT のテストデータ: 試験の uat.test で、テスト症例だけ（DB も MCP からの値をテスト症例に限る）
    def authorize_entry!
      return Access::Policy.authorize!(ctx, "data.entry", study: @study_id, site: @state.subject.study_site.site_id) unless @test_data

      Access::Policy.authorize!(ctx, "uat.test", study: @study_id)
      raise ServiceError.new(:PERMISSION_DENIED) unless @state.subject.is_test
    end

    # ------------------------------------------------------------ 1. lock_version
    def lock_form!
      conn.select_value(<<~SQL.squish, "DataCapture", [ @study_id, @event_instance_id, @form_oid ])
        SELECT id FROM form_instances WHERE study_id = $1 AND event_instance_id = $2 AND form_oid = $3 FOR UPDATE
      SQL
    end

    def check_version!
      fi = @state.form_instance
      if fi
        raise ActiveRecord::StaleObjectError.new(fi, "save") if @lock_version.nil? || fi.lock_version != @lock_version
      else
        raise ActiveRecord::StaleObjectError.new(nil, "save") unless @lock_version.nil? # 画面を開いた後に他の人が作った
        unless @defn.usable_form?(@state.event.event_oid, @form_oid)
          raise ServiceError.new(:STATE_CONFLICT, I18n.t("data_capture.errors.form_retired"))
        end
      end
    end

    # ------------------------------------------------------------ 2. 入力を保存済みの行に重ねる
    # 行: { id: 行番号か仮の名前, row_no:, new:, removed:, values: { item => { value:, state:, source:, stored:, reason:, touched: } } }
    def merge_rows
      groups = @defn.form(@form_oid)["item_groups"].index_by { _1["oid"] }
      merged = {}
      groups.each do |g, gdef|
        merged[g] = (@state.rows[g] || []).map do |r|
          { id: r[:row_no].to_s, row_no: r[:row_no], new: false, removed: r[:removed], entry_status: r[:entry_status],
            ever_completed: r[:ever_completed], values: r[:values].transform_values { |c| c.merge(stored: c, touched: false) } }
        end
        merged[g] = [ { id: "1", row_no: 1, new: true, removed: false, values: {} } ] if merged[g].empty? && gdef["repeating"] != true
      end
      next_no = merged.transform_values { |list| list.map { _1[:row_no] }.max || 0 }

      @rows_in.each do |g, list|
        gdef = groups[g]
        unless gdef
          @errors["form"] = I18n.t("data_capture.errors.unknown_group", group: g)
          next
        end
        Array(list).each do |r|
          r = r.respond_to?(:to_unsafe_h) ? r.to_unsafe_h : r.to_h
          row = if r["row_no"].present?
                  found = merged[g].find { _1[:row_no] == r["row_no"].to_i }
                  unless found
                    @errors["form"] = I18n.t("data_capture.errors.unknown_row", group: g)
                    next
                  end
                  found
          else
                  unless gdef["repeating"] == true
                    @errors["form"] = I18n.t("data_capture.errors.not_repeating", group: g)
                    next
                  end
                  key = r["key"].to_s
                  next if key.empty? || blank_row?(r["values"])

                  next_no[g] += 1
                  { id: key, row_no: next_no[g], new: true, removed: false, values: {} }.tap { merged[g] << _1 }
          end
          apply_input(g, row, r["values"] || {})
        end
      end
      merged
    end

    def blank_row?(values)
      (values || {}).values.all? do |c|
        c = c.to_h
        !truthy(c["not_done"]) && Normalize.blank?(c["value"])
      end
    end

    def truthy(v) = v == true || v.to_s == "true"

    def cell_id(g, row, item) = "#{g}.#{row[:id]}.#{item}"

    def apply_input(g, row, values)
      values = values.respond_to?(:to_unsafe_h) ? values.to_unsafe_h : values.to_h
      values.each do |item_oid, c|
        c = c.respond_to?(:to_unsafe_h) ? c.to_unsafe_h : c.to_h
        item = @defn.item(@form_oid, item_oid)
        key = cell_id(g, row, item_oid)
        if item.nil? || item.group_oid != g
          @errors[key] = I18n.t("data_capture.errors.unknown_item", item: item_oid)
          next
        end
        if row[:removed]
          @errors[key] = I18n.t("data_capture.errors.row_removed")
          next
        end
        next if item.derivation # 自動計算の項目は入力を使わない

        stored = row[:values][item_oid]&.dig(:stored)
        reason = c["reason"].to_s.strip.presence
        if truthy(c["not_done"])
          new_cell = { value: nil, num: nil, lo: nil, hi: nil, state: "not_done" }
        else
          value, error = Normalize.call(item, @defn, c["value"], stored: stored&.dig(:value))
          if error
            @errors[key] = error
            next
          end
          new_cell = { value: value&.value, num: value&.num, lo: value&.lo, hi: value&.hi, state: "value" }
        end
        if item.retired? && (stored.nil? ? new_cell[:value] || new_cell[:state] == "not_done" : differs?(stored, new_cell))
          @errors[key] = I18n.t("data_capture.errors.item_retired")
          next
        end
        row[:values][item_oid] = (row[:values][item_oid] || {}).merge(new_cell).merge(source: "entry", stored:, reason:, touched: true)
      end
    end

    def differs?(stored, cell) = stored[:value] != cell[:value] || stored[:state] != cell[:state]

    # ------------------------------------------------------------ 行の削除（6.3）
    def apply_removals(merged)
      @removals = []
      @removals_in.each do |r|
        g = r["group"].to_s
        row = (merged[g] || []).find { _1[:row_no] == r["row_no"].to_i && !_1[:new] }
        key = "#{g}.#{r['row_no']}:remove"
        if row.nil? || row[:removed]
          @errors[key] = I18n.t("data_capture.errors.unknown_row", group: g)
          next
        end
        unless @defn.form(@form_oid)["item_groups"].find { _1["oid"] == g }&.dig("repeating")
          @errors[key] = I18n.t("data_capture.errors.not_repeating", group: g)
          next
        end
        reason = r["reason"].to_s.strip.presence
        if reason ? reason.length < REASON_MIN : @state.reason_required?(row)
          @errors[key] = I18n.t("data_capture.errors.reason_required")
          next
        end
        row[:removed] = true
        row[:values].each_value { _1[:touched] = false } # 削除した行の値は変えない（残す）
        @removals << { group: g, row_no: row[:row_no], reason: }
      end
    end

    def live(merged)
      merged.transform_values do |list|
        list.reject { _1[:removed] }.map do |r|
          { row_no: r[:row_no], values: r[:values].transform_values { |c| { value: c[:value], state: c[:state] } } }
        end
      end
    end

    # ------------------------------------------------------------ 3・4. 表示条件と自動計算
    def apply_logic(merged)
      merged.each do |g, list|
        list.each do |row|
          next if row[:removed]

          @defn.items_of(@form_oid).select { _1.group_oid == g }.each do |item|
            lkey = Logic.cell_key(g, row[:row_no], item.oid)
            cell = row[:values][item.oid]
            if @logic.hidden?(lkey)
              # 非表示の項目に値（未実施を含む）が残っていれば、消すよう求める（自動では消さない）
              if cell && (cell[:value] || cell[:state] == "not_done")
                @errors[cell_id(g, row, item.oid)] = I18n.t("data_capture.errors.hidden_has_value")
              end
              next
            end
            next unless item.derivation

            d = @logic.derived[lkey]
            new_cell = { value: d&.value, num: d&.num, lo: d&.lo, hi: d&.hi, state: "value", source: "derived" }
            stored = cell&.dig(:stored)
            next if stored.nil? && d.nil?

            row[:values][item.oid] = (cell || {}).merge(new_cell).merge(stored:, touched: true,
                                                                        reason: I18n.t("data_capture.derived_reason"))
          end
        end
      end
    end

    # ------------------------------------------------------------ 5. 書くもの
    def changes(merged)
      out = []
      merged.each do |g, list|
        list.each do |row|
          row[:values].each do |item_oid, c|
            next unless c[:touched]

            stored = c[:stored]
            if stored.nil?
              next if c[:value].nil? && c[:state] == "value" # 空欄のまま
              next if reason_missing?(g, row, item_oid, c, not_done_reason?(item_oid, c, nil))

              out << c.merge(op: :insert, group: g, row:, item: item_oid)
            elsif differs?(stored, c)
              next if reason_missing?(g, row, item_oid, c, @state.reason_required?(row) || not_done_reason?(item_oid, c, stored))

              out << c.merge(op: :update, group: g, row:, item: item_oid)
            end
          end
        end
      end
      out
    end

    # 入力必須の項目を新しく未実施にするか（一時保存でも理由が要る。DS-05 決定 13）
    def not_done_reason?(item_oid, cell, stored)
      cell[:state] == "not_done" && stored&.dig(:state) != "not_done" && @defn.item(@form_oid, item_oid)&.required? == true
    end

    # 理由が要るのに足りなければ誤りにして true
    def reason_missing?(g, row, item_oid, cell, required)
      return false unless required && cell[:reason].to_s.length < REASON_MIN

      @errors["#{cell_id(g, row, item_oid)}:reason"] = I18n.t("data_capture.errors.reason_required")
      true
    end

    # 入力完了の条件（6.1）: 表示中の必須項目がすべて値か未実施。足りない項目のキーを返す
    def missing_required(merged)
      missing = []
      @defn.items_of(@form_oid).select { _1.required? && !_1.retired? }.each do |item|
        (merged[item.group_oid] || []).reject { _1[:removed] }.each do |row|
          next if @logic.hidden?(Logic.cell_key(item.group_oid, row[:row_no], item.oid))

          c = row[:values][item.oid]
          missing << cell_id(item.group_oid, row, item.oid) unless c && (c[:value] || c[:state] == "not_done")
        end
      end
      missing
    end

    # 新しい entry_status（変えないなら nil）
    def next_status(merged)
      complete_now = @state.form_instance&.complete?
      missing = missing_required(merged)
      if @complete && !complete_now
        missing.each { @errors[_1] ||= I18n.t("data_capture.errors.required") }
        return "complete"
      end
      return nil unless complete_now && missing.any?

      unless @confirm_reopen
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("data_capture.errors.confirm_reopen"), { confirm_reopen: true, missing: })
      end

      "in_progress"
    end

    # ------------------------------------------------------------ 書き込み
    def create_form_instance!
      id = conn.select_value(<<~SQL.squish, "DataCapture", [ @study_id, @state.event.id, @form_oid, @defn.version_id, ctx.actor.id ])
        INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id, created_by, updated_by)
        VALUES ($1, $2, $3, $4, $5, $5) RETURNING id
      SQL
      fi = FormInstance.find_by!(study_id: @study_id, id:)
      record_create(fi)
      fi
    rescue ActiveRecord::RecordNotUnique # 画面を開いた後に他の人が同じフォームを作った
      raise ActiveRecord::StaleObjectError.new(nil, "save")
    end

    def record_create(fi)
      Audit.record(action: "form_instance.create", study: @study_id, target: fi, target_ref: @form_oid,
                   subject_id: @state.subject.id, event_oid: @state.event.event_oid, form_oid: @form_oid,
                   new_value: { study_version_id: @defn.version_id, version: @defn.label, repeat_no: @state.event.repeat_no })
    end

    # 値を書く行（新しい行と、繰り返しでないグループの行 1）を作る
    def write_rows!(fi, merged)
      merged.each do |g, list|
        list.each do |row|
          next unless row[:new] && row[:values].values.any? { _1[:touched] && (_1[:value] || _1[:state] == "not_done") }

          conn.select_value(<<~SQL.squish, "DataCapture", [ @study_id, fi.id, g, row[:row_no], ctx.actor.id ])
            INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no, created_by) VALUES ($1, $2, $3, $4, $5) RETURNING id
          SQL
        end
      end
    end

    def write_removals!(fi)
      @removals.each do |r|
        conn.select_value(<<~SQL.squish, "DataCapture", [ r[:reason], @study_id, fi.id, r[:group], r[:row_no] ])
          UPDATE item_group_rows SET removed_at = now(), remove_reason = $1
           WHERE study_id = $2 AND form_instance_id = $3 AND group_oid = $4 AND row_no = $5 AND removed_at IS NULL RETURNING id
        SQL
        Audit.record(action: "item_group_row.remove", study: @study_id, target_ref: r[:group], subject_id: @state.subject.id,
                     event_oid: @state.event.event_oid, form_oid: @form_oid, row_no: r[:row_no], reason: r[:reason])
      end
    end

    def write_cell!(fi, c)
      conn.select_value("SELECT set_config('app.reason', $1, true)", "DataCapture", [ c[:reason].to_s ])
      params = [ c[:value], c[:num]&.to_s("F"), c[:lo], c[:hi], c[:state], c[:source], @study_id, fi.id, c[:group], c[:row][:row_no], c[:item] ]
      if c[:op] == :insert
        conn.select_value(<<~SQL.squish, "DataCapture", params + [ ctx.actor.id ])
          INSERT INTO item_data (value, value_num, value_date_lo, value_date_hi, state, source, study_id, form_instance_id, group_oid, row_no,
                                 item_oid, entered_by, updated_by)
          VALUES ($1, $2::numeric, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $12) RETURNING id
        SQL
      else
        conn.select_value(<<~SQL.squish, "DataCapture", params + [ ctx.actor.id ])
          UPDATE item_data SET value = $1, value_num = $2::numeric, value_date_lo = $3, value_date_hi = $4, state = $5, source = $6,
                               updated_by = $12
           WHERE study_id = $7 AND form_instance_id = $8 AND group_oid = $9 AND row_no = $10 AND item_oid = $11 RETURNING id
        SQL
      end
    end

    # 状態と lock_version（保存のたびに進める。同時の保存を STALE_OBJECT にするため）。行ごとに入力完了にするフォームの状態は
    # DB が行から決めた（edc_form_rows_sync）ため、lock_version だけを進める
    def finish_form!(fi, status)
      return bump_version!(fi) if @state.row_level?

      old = fi.entry_status
      new_status = status || old
      n = conn.update(<<~SQL.squish, "DataCapture", [ new_status, ctx.actor.id, @study_id, fi.id, fi.lock_version ])
        UPDATE form_instances SET entry_status = $1, updated_by = $2, updated_at = now(), lock_version = lock_version + 1
         WHERE study_id = $3 AND id = $4 AND lock_version = $5
      SQL
      raise ActiveRecord::StaleObjectError.new(fi, "save") unless n == 1
      return if new_status == old

      action = new_status == "complete" ? "form_instance.complete" : "form_instance.reopen"
      Audit.record(action:, study: @study_id, target: fi, target_ref: @form_oid, subject_id: @state.subject.id,
                   event_oid: @state.event.event_oid, form_oid: @form_oid,
                   old_value: { entry_status: old }, new_value: { entry_status: new_status },
                   reason: new_status == "in_progress" ? I18n.t("data_capture.auto_reopen_reason") : nil)
    end

    def bump_version!(fi)
      n = conn.update(<<~SQL.squish, "DataCapture", [ ctx.actor.id, @study_id, fi.id, fi.lock_version ])
        UPDATE form_instances SET updated_by = $1, updated_at = now(), lock_version = lock_version + 1
         WHERE study_id = $2 AND id = $3 AND lock_version = $4
      SQL
      raise ActiveRecord::StaleObjectError.new(fi, "save") unless n == 1
    end
  end
end
