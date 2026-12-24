# frozen_string_literal: true

module Subjects
  # Visit の予定（DS-05 決定 14・7.2）。spec の events[].window から、症例ごとに Visit の回の予定日・許容範囲・入力期限と状態を決める。
  # Db::Scope の中で呼ぶ
  #
  #   Subjects::Schedule.new(study_id:, defn:).call(subjects, now: Time.current)   # => { subject_id => [Slot, ...] }（spec の Visit の順）
  #
  # 日付: 起点（window.anchor の日。割付日・登録日・日付の項目の値。一時保存の値も使う。2026-12-15 のユーザーの決定）を Day 1 とし
  #       （Day 0 はない。in_window() と同じ）、n 回目の予定日 = target_day + (n − 1) × interval_days、
  #       許容範囲 = 予定日 − minus 〜 予定日 + plus、入力期限 = 許容範囲の終わり + 入力の猶予日数（study.visit_schedule.entry_grace_days。既定 14 日）
  # 状態（施設の時刻帯の今日で決める）:
  #   done（その回のフォーム（使用終了を除く）がすべて入力完了。入力するフォームのない割付の Visit は割付で）・undetermined（起点の日がない。予定日未定）・
  #   planned（許容範囲の始まりの 7 日より前）・soon（もうすぐ。7 日前から）・open（実施できる。許容範囲の中）・
  #   awaiting（入力待ち。許容範囲の後、入力期限まで）・overdue（期限切れ。入力期限の後）
  # 回: 開いた回すべてと、まだ開いていない次の 1 回（繰り返す Visit は最後に開いた回の次。max_repeats まで）
  # 対象外: 完了・中止・スクリーニング脱落・同意撤回の症例、ウィンドウのない Visit・log・unscheduled・使用終了の Visit、
  #         治療終了日のある症例の、type が scheduled の Visit のまだ開いていない回で、許容範囲の始まりが治療終了日より後のもの
  class Schedule
    include Db::Connection

    SOON_DAYS = 7
    # 一覧のセルに出す印（急ぐ順）。planned と done は出さない
    MARKS = %w[overdue awaiting open soon undetermined].freeze

    Slot = Data.define(:event_oid, :repeat_no, :instance_id, :status, :anchor, :target_on, :start_on, :end_on, :due_on) do
      def opened? = !instance_id.nil?

      def props
        { event_oid:, repeat_no:, opened: opened?, status:, anchor:, target_on: target_on&.iso8601, start_on: start_on&.iso8601,
          end_on: end_on&.iso8601, due_on: due_on&.iso8601 }
      end
    end

    COMPLETE_SQL = <<~SQL.squish
      SELECT event_instance_id, form_oid FROM form_instances
       WHERE study_id = $1 AND event_instance_id = ANY($2::bigint[]) AND entry_status = 'complete'
    SQL
    # 起点の項目の値（一時保存の値も。完全な日付だけ）
    ANCHORS_SQL = <<~SQL.squish
      SELECT s.id, r.ref, v.value_date
        FROM unnest($2::bigint[]) s(id) CROSS JOIN unnest($3::text[]) r(ref)
       CROSS JOIN LATERAL edc_subject_item_value($1, s.id, r.ref, false) v
    SQL

    # Day（Day 1 が起点で Day 0 はない）の日付。許容範囲の端の Day 0 は、始まりなら Day 1、終わりなら Day -1 と同じ（in_window と同じ）
    def self.day_date(anchor, day, edge = nil)
      day = (edge == :start ? 1 : -1) if day.zero?
      day.positive? ? anchor + (day - 1) : anchor + day
    end

    # n 回目の [予定日, 許容範囲の始まり, 終わり]
    def self.window_dates(window, anchor, repeat_no)
      target = window["target_day"].to_i + ((repeat_no - 1) * window["interval_days"].to_i)
      [ day_date(anchor, target), day_date(anchor, target - window["minus"].to_i, :start), day_date(anchor, target + window["plus"].to_i, :end) ]
    end

    def initialize(study_id:, defn:)
      @study_id = study_id
      @defn = defn
      @grace = defn.entry_grace_days
    end

    # 予定を作る Visit（ウィンドウがあり、使用終了でなく、log・unscheduled でないもの）
    def events = @events ||= @defn.events.select { _1["window"].is_a?(Hash) && !_1.key?("retired") && !%w[log unscheduled].include?(_1["type"]) }

    def call(subjects, now: Time.current)
      targets = subjects.reject { _1.ended? || _1.withdrawn? }
      return subjects.to_h { [ _1.id, [] ] } if targets.empty? || events.empty?

      ids = targets.map(&:id)
      instances = EventInstance.where(study_id: @study_id, subject_id: ids).order(:repeat_no).group_by { [ _1.subject_id, _1.event_oid ] }
      complete = completed_forms(instances.values.flatten.map(&:id))
      anchors = item_anchors(ids)
      today = today_by_site(targets, now)
      @rand_targets = Randomization::VisitTargets.new(study_id: @study_id, defn: @defn, subject_ids: ids)
      subjects.to_h do |s|
        next [ s.id, [] ] unless targets.include?(s)

        [ s.id, events.flat_map { slots(s, _1, instances[[ s.id, _1["oid"] ]] || [], complete, anchors, today.fetch(s.study_site_id)) } ]
      end
    end

    # 1 つの症例の Visit の回の [予定日, 許容範囲の始まり, 終わり]（起点の日がなければ nil。MCP の逸脱一覧に使う）
    def window_on(subject, event_oid, repeat_no)
      window = @defn.event(event_oid)&.dig("window") or return nil
      ref = window["anchor"]
      anchors = ref.to_s.start_with?("SYS.") ? {} : item_anchors([ subject.id ], [ ref ])
      anchor = anchor_date(subject, ref, anchors) or return nil
      self.class.window_dates(window, anchor, repeat_no)
    end

    # 一覧のセルの印（その Visit の回のうち、いちばん急ぐもの。なければ nil）
    def self.mark(slots) = slots.select { MARKS.include?(_1.status) }.min_by { MARKS.index(_1.status) }

    # 画面に渡す形（起点の名前を足す。予定日未定のときの「…を入れると予定が出ます」に使う）
    def props(slot) = slot.props.merge(anchor_label: anchor_label(slot.anchor))

    def anchor_label(ref)
      stage = EdcSpec::Randomizations.rand_date_stage(ref)
      return I18n.t("subjects.schedule.anchor_randdt_stage", stage:) if stage && stage > 1

      case ref
      when "SYS.RANDDT" then I18n.t("subjects.schedule.anchor_randdt")
      when "SYS.ENRLDT" then I18n.t("subjects.schedule.anchor_enrldt")
      else
        f, i = ref.to_s.split(".", 2)
        DataCapture::Presenter.text(@defn.item(f, i)&.spec&.dig("label")).presence || ref
      end
    end

    private

    def slots(subject, event, list, complete, anchors, today)
      anchor = anchor_date(subject, event.dig("window", "anchor"), anchors)
      occurrences(event, list).filter_map do |n, ei|
        slot(subject, event, n, ei, anchor, complete, today)
      end
    end

    # [[回, 記録 or nil], ...]: 開いた回と、まだ開いていない次の 1 回
    def occurrences(event, list)
      out = list.map { [ _1.repeat_no, _1 ] }
      if event["repeating"] == true
        nxt = (list.last&.repeat_no || 0) + 1
        out << [ nxt, nil ] if event["max_repeats"].nil? || nxt <= event["max_repeats"].to_i
      elsif list.empty?
        out << [ 1, nil ]
      end
      out
    end

    def slot(subject, event, repeat_no, instance, anchor, complete, today)
      ref = event.dig("window", "anchor")
      base = { event_oid: event["oid"], repeat_no:, instance_id: instance&.id, anchor: ref }
      dates = anchor && self.class.window_dates(event["window"], anchor, repeat_no)
      target, start, finish = dates
      if instance.nil? && dates && event["type"] == "scheduled" && subject.treatment_ended_on && start > subject.treatment_ended_on
        return nil
      end

      due = finish && (finish + @grace)
      Slot.new(**base, status: status(subject, event, instance, complete, today, start, finish, due), target_on: target, start_on: start,
                       end_on: finish, due_on: due)
    end

    def status(subject, event, instance, complete, today, start, finish, due)
      return "done" if instance && done?(subject, event, instance, complete)
      return "undetermined" unless start
      return "planned" if today < start - SOON_DAYS
      return "soon" if today < start
      return "open" if today <= finish
      return "awaiting" if today <= due

      "overdue"
    end

    # その回のフォーム（使用終了を除く）がすべて入力完了。入力するフォームのない割付の Visit は割付で完了（症例一覧の「割付待ち」と同じ。
    # Subjects::Grid。2026-12-15 のユーザーの選択「割付の Visit だけフォームなし可」）。群ごとの割付は症例の群の割付の Visit だけ（DS-09 決定 22）、
    # 2 段目からの割付（再割付。決定 23）はその段の割付を待つ症例だけ
    def done?(subject, event, instance, complete)
      expected = @defn.event_forms(event["oid"]).reject { |_, retired| retired }.map(&:first)
      return false if expected.empty? && @rand_targets&.waiting?(subject.id, event["oid"])

      expected.all? { complete.include?([ instance.id, _1 ]) }
    end

    def anchor_date(subject, ref, anchors) = ref.to_s.start_with?("SYS.") ? subject.system_date(ref) : anchors[[ subject.id, ref ]]

    def completed_forms(instance_ids)
      return Set.new if instance_ids.empty?

      conn.select_rows(COMPLETE_SQL, "Subjects::Schedule", [ @study_id, "{#{instance_ids.join(',')}}" ]).to_set { [ _1[0].to_i, _1[1] ] }
    end

    def item_anchors(subject_ids, refs = events.map { _1.dig("window", "anchor") }.reject { _1.to_s.start_with?("SYS.") }.uniq)
      return {} if refs.empty?

      rows = conn.select_rows(ANCHORS_SQL, "Subjects::Schedule",
                              [ @study_id, "{#{subject_ids.join(',')}}", "{#{refs.map { %("#{_1}") }.join(',')}}" ])
      rows.each_with_object({}) { |(id, ref, date), h| h[[ id.to_i, ref ]] = date && Date.parse(date.to_s) }
    end

    # 施設の時刻帯の今日（study_site_id → Date）
    def today_by_site(subjects, now)
      zones = StudySite.where(study_id: @study_id, id: subjects.map(&:study_site_id).uniq).pluck(:id, :timezone)
      zones.to_h { |id, tz| [ id, now.in_time_zone(tz).to_date ] }
    end
  end
end
