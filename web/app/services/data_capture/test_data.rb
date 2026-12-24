# frozen_string_literal: true

module DataCapture
  # UAT のテスト症例とデータ（DS-05 11 章。MCP の uat_testdata_plan / uat_testdata_apply）。URS-DAT-006 の例外として、
  # UAT（と開発）のテスト症例に限り MCP から値を入れられる（本番は DB がテスト症例の作成・MCP からの値・削除を拒む）。
  #
  #   plan = DataCapture::TestData.plan(study_id:, input:)    # Db::Scope の中で。何も書かない計算（構成の確かめと値の正規化）
  #   DataCapture::TestData::Apply.call(ctx, study:, input:, plan_digest:, plan_id:) { mcp_plan_apply }   # => Result(value: plan)
  #
  # input は tools.yaml の uat_testdata_plan の形（mode・subjects[]）。expect（チェックの期待）は plan の入力に残し、
  # uat_check_run（DS-06）が使う。値は画面と同じ SaveForm で保存する（正規化・表示条件・自動計算。URS-MCP-002）。
  # 表示条件で隠れる項目の値など、ほかのフォームの値で決まる誤りは適用のときに分かる（INVALID_INPUT。plan は未適用のまま残る）
  module TestData
    Message = StudyBuild::Plan::Message
    # SYS.RANDDT2… は同じ症例の再割付の段ごとの割付日（DS-09 決定 23。subjects.rand_dates に入れる）
    SYSTEM_VALUES = %w[SYS.ENRLDT SYS.RANDDT SYS.RANDDT2 SYS.RANDDT3 SYS.RANDDT4 SYS.RANDDT5].freeze

    module_function

    def plan(study_id:, input:) = Builder.new(study_id, input).build

    # 計算の結果。entries は適用の材料（症例ごとの施設・日付・状態と、Visit ごとのフォームの SaveForm の rows）
    class Plan
      attr_reader :mode, :entries, :errors, :rejected, :replaced, :digest

      def initialize(mode:)
        @mode = mode
        @entries = []
        @errors = []
        @rejected = []
        @replaced = 0
      end

      attr_writer :replaced

      def error(path, message) = @errors << Message.new(severity: "error", path:, message:)

      def reject(at, reason)
        @rejected << { "at" => at, "reason" => reason }
        error(at, reason)
      end

      def applicable? = errors.empty? && entries.any?

      def summary
        forms = entries.sum { |e| e["visits"].sum { _1["forms"].size } }
        { "subjects" => entries.size, "forms" => forms, "values" => entries.sum { _1["values"] }, "replaced_subjects" => replaced }
      end

      # MCP の Change の形（症例ごとに 1 行）
      def change_rows
        entries.map do |e|
          visits = e["visits"].map { "#{_1['event']}##{_1['repeat']}(#{_1['forms'].map { |f| f['form'] }.join(',')})" }
          { "op" => "add", "path" => "subjects/#{e['subject']}",
            "summary" => I18n.t("data_capture.test_data.change", subject: e["subject"], site: e["site"], visits: visits.join(" "),
                                                                  values: e["values"]) }
        end
      end

      def finish(base)
        @digest = "sha256:#{EdcSpec::Jcs.sha256_hex({ 'base' => base, 'mode' => mode, 'entries' => entries })}"
        self
      end

      # 適用の前の確かめ: 計算し直した plan が確かめた plan と違う（エラーが出た・内容が違う）なら STALE_OBJECT。
      # 適用できる plan であることは DB（mcp_plan_apply）が先に確かめているため、ここでのエラーは plan の後の変化による
      def verify!(digest)
        return if applicable? && digest.to_s == self.digest

        raise ServiceError.new(:STALE_OBJECT, I18n.t("data_capture.test_data.stale"), { errors: errors.map(&:to_h) })
      end
    end

    class Builder
      def initialize(study_id, input)
        @study_id = study_id
        @input = input
        @plan = Plan.new(mode: input["mode"])
      end

      def build
        version = Definition.current_version(@study_id)
        unless version
          @plan.error("study", t(:no_version))
          return @plan.finish({})
        end

        @defn = Definition.for_version(version)
        @sites = StudySite.where(study_id: @study_id).index_by(&:site_code)
        existing = Subject.where(study_id: @study_id, is_test: true).order(:subject_no).pluck(:subject_no)
        @plan.replaced = existing.size if @plan.mode == "replace"
        seen = Set.new
        Array(@input["subjects"]).each_with_index do |s, i|
          path = "subjects[#{i}]"
          no = s["subject"].to_s
          if seen.include?(no)
            @plan.error("#{path}.subject", t(:duplicate_subject, subject: no))
            next
          end
          seen << no
          if @plan.mode != "replace" && existing.include?(no)
            @plan.error("#{path}.subject", t(:subject_exists, subject: no))
            next
          end
          entry = subject_entry(s, path)
          @plan.entries << entry if entry
        end
        @plan.finish({ "study_version_id" => version.id, "test_subjects" => @plan.mode == "replace" ? existing : [],
                       "sites" => @plan.entries.map { _1["site"] }.uniq.sort.to_h { [ _1, @sites[_1].lock_version ] } })
      end

      private

      def t(key, **) = I18n.t("data_capture.test_data.#{key}", **)

      def subject_entry(s, path)
        no = s["subject"].to_s
        ss = @sites[s["site"].to_s]
        if ss.nil? || ss.status != "enrolling"
          @plan.error("#{path}.site", ss ? t(:site_not_enrolling, site: ss.site_code) : t(:unknown_site, site: s["site"]))
          return nil
        end
        dates = system_values(s["system_values"] || {}, "#{path}.system_values", ss) or return nil

        values = 0
        keys = Set.new
        visits = Array(s["visits"]).each_with_index.map do |v, j|
          vpath = "#{path}.visits[#{j}]"
          event = @defn.event(v["event"].to_s)
          repeat = (v["repeat"] || 1).to_i
          if event.nil? || event.key?("retired")
            @plan.error("#{vpath}.event", t(:unknown_event, event: v["event"]))
            next nil
          end
          if repeat > 1 && !(event["repeating"] == true || event["type"] == "unscheduled")
            @plan.error("#{vpath}.repeat", t(:not_repeating_event, event: event["oid"]))
            next nil
          end
          unless keys.add?([ event["oid"], repeat ])
            @plan.error(vpath, t(:duplicate_visit, event: event["oid"], repeat:))
            next nil
          end
          forms = Array(v["forms"]).each_with_index.filter_map do |f, k|
            form = form_entry(no, event["oid"], repeat, f, "#{vpath}.forms[#{k}]")
            values += form.delete("count") if form
            form
          end
          if forms.map { _1["form"] }.uniq.size != forms.size
            @plan.error("#{vpath}.forms", t(:duplicate_form, event: event["oid"]))
            next nil
          end
          { "event" => event["oid"], "repeat" => repeat, "forms" => forms }
        end
        # 種類が log の Visit は、入力になくても画面の登録と同じく開く（フォームなし。2026-12-13 のユーザーの決定）
        @defn.auto_open_events.each { |oid| visits << { "event" => oid, "repeat" => 1, "forms" => [] } if keys.add?([ oid, 1 ]) }
        { "subject" => no, "site" => ss.site_code, "study_site_id" => ss.id, **dates, "visits" => visits.compact, "values" => values }
      end

      # 登録日（SYS.ENRLDT。なければ割付日、それもなければ施設の今日）と割付日（SYS.RANDDT。割付のある試験だけ）。状態は割付日があれば
      # randomized、なければ screening。2 段目からの割付日（SYS.RANDDT2…）はその段の割付が spec にあり、前の段の割付日の後だけ
      def system_values(sv, path, ss)
        parsed = {}
        SYSTEM_VALUES.each do |key|
          next if sv[key].blank?

          parsed[key] = Date.iso8601(sv[key].to_s)
        rescue Date::Error
          @plan.error("#{path}.#{key}", t(:bad_date, key:))
          return nil
        end
        if parsed["SYS.RANDDT"] && !EdcSpec::Randomizations.any?(@defn.spec)
          @plan.error("#{path}.SYS.RANDDT", t(:no_randomization))
          return nil
        end
        enrolled = parsed["SYS.ENRLDT"] || parsed["SYS.RANDDT"] || Time.current.in_time_zone(ss.timezone).to_date
        if parsed["SYS.RANDDT"] && parsed["SYS.RANDDT"] < enrolled
          @plan.error("#{path}.SYS.RANDDT", t(:rand_before_enrollment))
          return nil
        end
        rand_dates = stage_dates(parsed, path) or return nil
        { "enrolled_on" => enrolled.iso8601, "randomized_on" => parsed["SYS.RANDDT"]&.iso8601,
          "status" => parsed["SYS.RANDDT"] ? "randomized" : "screening" }.merge(rand_dates.empty? ? {} : { "rand_dates" => rand_dates })
      end

      # 2 段目からの割付日 { "2" => "2027-03-01" }。誤りは nil（DB の edc_rand_dates_check と同じ条件を先に確かめる）
      def stage_dates(parsed, path)
        stages = EdcSpec::Randomizations.stages(@defn.spec)
        prev = parsed["SYS.RANDDT"]
        (2..5).each_with_object({}) do |k, out|
          key = "SYS.RANDDT#{k}"
          date = parsed[key] or next
          message = if !stages.include?(k) then t(:no_stage, key:, stage: k)
          elsif prev.nil? || out.size != k - 2 then t(:no_prev_stage, key:)
          elsif date < prev then t(:stage_before_prev, key:)
          end
          if message
            @plan.error("#{path}.#{key}", message)
            return nil
          end
          out[k.to_s] = date.iso8601
          prev = date
        end
      end

      # フォーム 1 つ: SaveForm の rows（繰り返しでない項目は各グループの行 1、繰り返しグループは新しい行）と値の数
      def form_entry(no, event_oid, repeat, f, path)
        form_oid = f["form"].to_s
        unless @defn.usable_form?(event_oid, form_oid)
          @plan.error("#{path}.form", t(:unknown_form, form: form_oid, event: event_oid))
          return nil
        end

        at = "#{no}/#{event_oid}##{repeat}/#{form_oid}"
        rows = {}
        count = 0
        (f["values"] || {}).each do |item_oid, raw|
          item = item_of(form_oid, item_oid, "#{at}.#{item_oid}", repeating: false) or next
          next unless normalized?(item, raw, "#{at}.#{item_oid}")

          ((rows[item.group_oid] ||= [ { "row_no" => 1, "values" => {} } ]).first["values"])[item_oid] = { "value" => raw }
          count += 1 unless Normalize.blank?(raw)
        end
        (f["rows"] || {}).each do |group_oid, list|
          group = @defn.form(form_oid)["item_groups"].find { _1["oid"] == group_oid }
          unless group && group["repeating"] == true
            @plan.reject("#{at}.#{group_oid}", t(:not_repeating_group, group: group_oid))
            next
          end
          Array(list).each_with_index do |row, n|
            values = {}
            (row || {}).each do |item_oid, raw|
              cell_at = "#{at}.#{group_oid}[#{n + 1}].#{item_oid}"
              item = item_of(form_oid, item_oid, cell_at, repeating: true, group: group_oid) or next
              next unless normalized?(item, raw, cell_at)

              values[item_oid] = { "value" => raw }
              count += 1 unless Normalize.blank?(raw)
            end
            (rows[group_oid] ||= []) << { "key" => "n#{n + 1}", "values" => values }
          end
        end
        { "form" => form_oid, "rows" => rows, "count" => count }
      end

      def item_of(form_oid, item_oid, at, repeating:, group: nil)
        item = @defn.item(form_oid, item_oid.to_s)
        reason = if item.nil? || item.retired? then t(:unknown_item, item: item_oid)
        elsif item.repeating != repeating then t(repeating ? :not_in_group : :use_rows, item: item_oid)
        elsif group && item.group_oid != group then t(:not_in_group, item: item_oid)
        elsif item.derivation then t(:derived_item, item: item_oid)
        end
        return item unless reason

        @plan.reject(at, reason)
        nil
      end

      def normalized?(item, raw, at)
        unless raw.nil? || raw.is_a?(String) || raw.is_a?(Numeric) || (raw.is_a?(Array) && raw.all?(String))
          @plan.reject(at, t(:bad_value))
          return false
        end
        _value, error = Normalize.call(item, @defn, raw.is_a?(Numeric) ? raw.to_s : raw)
        return true unless error

        @plan.reject(at, error)
        false
      end
    end

    # 適用（DS-05 11 章、DS-08 6.3）。1 つのトランザクションで: 計算し直して確かめた plan と同じこと →（replace なら）テスト症例の削除 →
    # テスト症例（TEST-…、is_test）の作成 → Visit を開く → フォームの保存（SaveForm。値の発生源は DB が test_data にする）→ 記録
    class Apply < ApplicationService
      include Db::Connection

      LOCK_SQL = "SELECT count(*) FROM pg_advisory_xact_lock(hashtextextended('edc.uat_testdata.' || $1::text, 0))"
      SUBJECT_SQL = <<~SQL.squish
        INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on, randomized_on, rand_dates)
        VALUES ($1, $2, $3, true, $4, $5::date, $6::date, $7::jsonb) RETURNING id
      SQL
      EVENT_SQL = <<~SQL.squish
        INSERT INTO event_instances (study_id, subject_id, event_oid, repeat_no, opened_after_end_confirmed, opened_by, channel)
        VALUES ($1, $2, $3, $4, false, $5, $6) RETURNING id
      SQL

      def initialize(ctx, study:, input:, plan_digest:, plan_id:)
        super(ctx)
        @study_id = Integer(study.respond_to?(:id) ? study.id : study)
        @input = input
        @digest = plan_digest.to_s
        @plan_id = plan_id
      end

      private

      def target_study_ids = [ @study_id ]
      def authorize! = Access::Policy.authorize!(ctx, "uat.test", study: @study_id)

      def perform
        conn.select_value(LOCK_SQL, "DataCapture::TestData", [ @study_id ])
        plan = TestData.plan(study_id: @study_id, input: @input)
        plan.verify!(@digest)
        purged = plan.mode == "replace" ? conn.select_value("SELECT uat_purge_test_subjects($1)", "DataCapture::TestData", [ @study_id ]).to_i : 0
        plan.entries.each { create_subject!(_1) }
        Audit.record(action: "uat_testdata.apply", study: @study_id, target_ref: Study.find(@study_id).oid,
                     new_value: { mode: plan.mode, summary: plan.summary, purged:, plan_id: @plan_id, plan_digest: plan.digest })
        plan
      end

      def create_subject!(e)
        id = conn.select_value(SUBJECT_SQL, "DataCapture::TestData",
                               [ @study_id, e["study_site_id"], e["subject"], e["status"], e["enrolled_on"], e["randomized_on"],
                                 (e["rand_dates"] || {}).to_json ])
        subject = Subject.find_by!(study_id: @study_id, id:)
        Audit.record(action: "subject.register", study: @study_id, target: subject, target_ref: subject.subject_no, subject_id: subject.id,
                     new_value: { subject_no: subject.subject_no, site_code: e["site"], status: subject.status, is_test: true,
                                  enrolled_on: subject.enrolled_on.iso8601, randomized_on: subject.randomized_on&.iso8601,
                                  rand_dates: subject.rand_dates.presence }.compact)
        e["visits"].each { open_visit!(subject, _1) }
      end

      def open_visit!(subject, v)
        id = conn.select_value(EVENT_SQL, "DataCapture::TestData", [ @study_id, subject.id, v["event"], v["repeat"], ctx.actor.id, ctx.channel ])
        ei = EventInstance.find_by!(study_id: @study_id, id:)
        Audit.record(action: "event_instance.open", study: @study_id, target: ei, target_ref: v["event"], subject_id: subject.id,
                     event_oid: v["event"], new_value: { repeat_no: v["repeat"], opened_after_end_confirmed: false })
        v["forms"].each do |f|
          SaveForm.call_in_scope(ctx, study: @study_id, event_instance: ei, form_oid: f["form"], lock_version: nil, rows: f["rows"],
                                      test_data: true)
        rescue ServiceError => e
          at = "#{subject.subject_no}/#{v['event']}##{v['repeat']}/#{f['form']}"
          raise ServiceError.new(e.code, "#{at}: #{e.message}", e.details.merge(at:))
        end
      end
    end
  end
end
