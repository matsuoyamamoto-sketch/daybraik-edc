# frozen_string_literal: true

module Exports
  # ダミーデータ（DS-12 決定 23。段階 15 の 15-3）。入力に使っている版の spec だけから、データの出力と同じ形の行（export_subject_rows・
  # export_item_rows の Hash）を作る。DB の値は読まない。
  #
  #   gen = Dummy.new(spec:, datasets:, options: { "subjects" => 20, "site_count" => 2, "seed" => 1, "missing_rate" => 5 },
  #                   now: 抽出時点, tz: "Asia/Tokyo", lang: "ja")   # 作成日は抽出時点の依頼者のタイムゾーンの日付
  #   gen.subjects            # => [{ "site_code" => "D01", "subject_no" => "DUMMY-001", "status" => …, "arm_code" => …, … }]
  #   gen.items("DM")         # => [{ "dataset" => "DM", "event_oid" => "SCR", "item_oid" => "SEX", "value" => "M", … }]（出力の並び）
  #   gen.arms                # => [{ code:, label: }]（割付のある試験だけ。ダミーの群の列を足す）
  #
  # 作り方（2026-12-14 のユーザーの決定）:
  # - 実施中の試験のように: Day 1（割付日。割付がなければ登録日）を作成日の前の 1 年に散らし、spec の Visit の予定（window の起点・
  #   予定日・前後の幅）で日付を決める。作成日より後の Visit は作らない。約 1 割をスクリーニング脱落、約 15% を中止にし、
  #   予定の Visit がすべて済んだ症例は完了にする。完了・中止の後は追跡の Visit を間隔ごとに作る。種類が log の Visit は登録の日に開く。
  # - 値は入力の規則を守る: 範囲・選択肢・桁数・小数の桁・部分日付の不明の範囲。Visit のフォームの日付は Visit の日、log のフォームの
  #   日付は登録から終了（又は作成日）までで、同じ行の後の日付は前の日付より後。生年月日（age() の最初の引数か BRTH で始まる項目）は
  #   20〜85 歳。自由記載は「項目名 番号」。表示の条件で隠れる項目は空、自動計算の項目は計算した値（DataCapture::Logic。画面と同じ）。
  # - 欠測: 自動計算でない項目の値を、指定の割合で空（未入力）か未実施にする（半分ずつ）。繰り返す項目グループの行は症例ごとに 0〜4。
  # - 割付のある試験は、spec の群と比からでたらめにダミーの群を選ぶ（本当の割付とは関係ない）。割付番号は割付日の順に R0001…、
  #   因子の水準は因子の水準のコード（なければ選択肢のコード、施設の因子は施設番号）からでたらめに選ぶ（キーオープンの後のデータの
  #   出力と同じ列にそろえる。DS-09 8.1。2026-12-15 のユーザーの選択「足してそろえる」）。群のほかの値が変わらないよう別の乱数を使う。
  # - 群ごとの割付（DS-09 決定 22）は、症例の群（群の項目の選択肢）をでたらめに選んで群の項目の値にし（欠測にしない）、その群の割付の
  #   群と比からダミーの群を選ぶ。割付のない群の症例は割り付けず（組み入れ）、spec の決まった群があればそれを群の列に入れる。
  # - 同じ症例の再割付（決定 23）は、前の段に割り付けた症例で、その段の割付の Visit が作成日・治療終了日までにあれば、前の段の群が
  #   対象の群（target.arms）に入る割付からでたらめに選んで（どれにも対象の条件があれば「対象でない」も選びうる。条件の値は見ない）
  #   その段の群と比からダミーの群を選ぶ。割付日はその Visit の日（RANDDT2…）、割付番号は段をまたいで割付日の順に R0001…。
  #   段の割付の Visit（window なし）は前の Visit の 1〜4 週後。乱数は別にし、段のない試験のデータは変わらない
  # - 同じ版・シード値・作成日なら同じデータになる（乱数は Random.new(シード値) だけ。入力日時だけは抽出時点より後にしない）
  class Dummy
    PERIOD_DAYS = 365
    LEAD_DAYS = 14
    SCREEN_FAIL = 0.10
    DISCONTINUE = 0.15
    ROWS = 0..4
    FOLLOW_UP_DAYS = 90
    ENTERED_BY = "dummy"
    BIRTH_AGES = 20..85
    AGE_REF = /\bage\(\s*([A-Z][A-Z0-9_]*\.[A-Z][A-Z0-9_]*)/

    attr_reader :subjects

    def initialize(spec:, datasets:, options:, now:, tz:, lang:)
      @spec = spec
      @defn = DataCapture::Definition.new(spec)
      @rng = Random.new(Integer(options.fetch("seed")))
      @strata_rng = Random.new(Integer(options.fetch("seed")) + 7919)
      @cohort_rng = Random.new(Integer(options.fetch("seed")) + 104_729)
      @stage_rng = Random.new(Integer(options.fetch("seed")) + 1_299_709)
      @designs = EdcSpec::Randomizations.designs(spec)
      @later = EdcSpec::Randomizations.stages(spec) - [ 1 ]
      @cohort_item = EdcSpec::Randomizations.cohort_item(spec)
      @count = Integer(options.fetch("subjects"))
      @site_count = Integer(options.fetch("site_count"))
      @missing = Integer(options.fetch("missing_rate")) / 100.0
      @tz = ActiveSupport::TimeZone[tz] || ActiveSupport::TimeZone["Asia/Tokyo"]
      @now = now.in_time_zone(@tz)
      @today = @now.to_date
      @lang = lang
      @dataset_of = datasets.each_with_object({}) do |d, h|
        Array(d["group_oids"].is_a?(String) ? d["group_oids"].split : d["group_oids"]).each { |g| h[[ d["form_oid"], g ]] = d["dataset"] }
      end
      @births = birth_items
      @text_no = Hash.new(0)
      @subjects = []
      @rows = Hash.new { |h, k| h[k] = [] }
      generate
    end

    def items(form_oid) = @rows.fetch(form_oid, [])

    # 割付の群（ダミーの群の列の説明に使う。群ごとの割付は割付をまたいだ 1 段目の群と決まった群）。割付のない試験は空
    def arms
      EdcSpec::Randomizations.arm_list(@spec).map { |a| { code: a["code"].to_s, label: text(a["name"]) } }
    end

    private

    # ---------------------------------------------------------------- 症例と Visit
    def generate
      width = [ 3, @count.to_s.size ].max
      (1..@count).each do |i|
        site = format("D%02d", ((i - 1) % @site_count) + 1)
        subject_no = "DUMMY-#{i.to_s.rjust(width, '0')}"
        plan = plan_subject
        @subjects << subject_row(site, subject_no, plan)
        fill(site, subject_no, plan)
      end
      number_allocations
      @subjects.sort_by! { _1.values_at("site_code", "subject_no") }
      @rows.each_value { |rows| rows.sort_by! { row_order(_1) } }
    end

    # 割付番号（割付日・症例番号・段の順に R0001…。2 段目からの割付も同じ番号の並び）と因子の水準（段をまたいだ層の列の並び）
    def number_allocations
      allocated = @subjects.select { _1["randomized_on"] }.flat_map do |r|
        [ [ r["randomized_on"], r["subject_no"], 1, r ] ] + r["rand_dates"].map { |k, date| [ date, r["subject_no"], k.to_i, r ] }
      end
      allocated.sort_by { _1.take(3) }.each_with_index do |(_date, _no, stage, r), i|
        suffix = EdcSpec::Randomizations.stage_suffix(stage)
        r["allocation_no#{suffix}"] = format("R%04d", i + 1)
        rand_id = r["rand_id#{suffix}"]
        levels = factor_choices(rand_id).map do |item, codes|
          if item == Randomization::Design::SITE_FACTOR then r["site_code"]
          elsif (k = EdcSpec::Randomizations.arm_factor_stage(item)) && codes.empty? then r["arm_code#{EdcSpec::Randomizations.stage_suffix(k)}"]
          else codes.sample(random: @strata_rng)
          end
        end
        slots = EdcSpec::Randomizations.levels_in_slots(@spec, rand_id, levels)
        r["levels"] = slots.each_with_index.map { |v, j| v.nil? ? Array(r["levels"])[j] : v }
      end
      @subjects.each { |r| r.delete_if { |k, _| k.start_with?("rand_id") } }
    end

    # 割付の因子と水準のコード（群ごとの割付は割付ごと）
    def factor_choices(rand_id)
      @factor_choices ||= {}
      @factor_choices[rand_id] ||= Array(@designs.find { _1.id == rand_id }&.design&.dig("factors")).map do |f|
        codes = if f["levels"].is_a?(Array)
                  f["levels"].map { _1["code"].to_s }
        else
                  form_oid, item_oid = f["item"].to_s.split(".", 2)
                  item = item_oid && @defn.item(form_oid, item_oid)
                  item&.codelist ? @defn.codes(item.codelist).map { _1["code"].to_s } : []
        end
        [ f["item"].to_s, codes ]
      end
    end

    # 症例の予定。first は登録日（同意の日。最初の Visit か Day 1 の早いほう）で、作成日より後にはしない（後なら全体を前にずらす）。
    # Day 1 は作成日の 2 週後までにし、Day 1 がまだ来ていない症例はスクリーニング中にする
    def plan_subject
      d1 = @today + LEAD_DAYS - @rng.rand(PERIOD_DAYS + LEAD_DAYS)
      sched = schedule(d1)
      first = (sched.map(&:last) + [ d1 ]).min
      if first > @today
        shift = (first - @today).to_i
        d1 -= shift
        sched = sched.map { |e, date| [ e, date - shift ] }
        first = @today
      end
      pre = sched.select { |_e, date| date < d1 }
      roll = @rng.rand
      plan = { d1:, first:, status: "screening", visits: [], eligible: nil, randomized: nil, treatment_ended: nil, ended: nil, arm: nil,
               cohort: pick_cohort, rand_id: nil }
      if roll < SCREEN_FAIL && pre.any?
        plan[:visits] = pre.select { |_e, date| date <= @today }
        ended = pre.map(&:last).max + @rng.rand(0..7)
        plan.merge!(status: "screen_failed", ended:) if ended <= @today
      elsif d1 > @today
        plan[:visits] = pre.select { |_e, date| date <= @today }
      else
        enroll(plan, sched, d1, roll)
      end
      treatment_end(plan)
      restage(plan)
      plan[:visits] += follow_ups(plan[:ended]) if %w[completed discontinued].include?(plan[:status])
      plan[:visits] += follow_ups(plan[:treatment_ended]) if plan[:status] == "treatment_ended"
      plan
    end

    # 治療終了日（DS-05 4.2）: spec の treatment_end のフォームを使う Visit の日。終了していない症例はその Visit の後は治療終了（観察中）
    def treatment_end(plan)
      return unless treatment_event && %w[enrolled randomized completed discontinued].include?(plan[:status])

      date = plan[:visits].find { |e, _| e == treatment_event }&.last or return
      plan[:treatment_ended] = date
      plan[:status] = "treatment_ended" if %w[enrolled randomized].include?(plan[:status])
    end

    # 2 段目からの割付（DS-09 決定 23）。段ごとに { rand_id:, arm:, date: }。前の段がない・対象がない・その段の割付の Visit が
    # まだない・治療終了日の後なら、その段から後は割り付けない
    def restage(plan)
      plan[:stages] = {}
      return if plan[:rand_id].nil? || @later.empty?

      prev_arm = plan[:arm]&.dig("code").to_s
      prev_date = plan[:randomized]
      @later.each do |k|
        pool = @designs.select { |d| d.stage == k && (!d.target&.dig("arms").is_a?(Array) || d.target["arms"].include?(prev_arm)) }
        break if pool.empty?

        pool += [ nil ] if pool.all? { _1.target&.dig("condition").present? }
        design = pool.sample(random: @stage_rng) or break
        date = plan[:visits].find { |e, *_| e == design.trigger_event }&.dig(1) or break
        break if date < prev_date || (plan[:treatment_ended] && date > plan[:treatment_ended])

        arm = pick_arm(design.design, @stage_rng)
        plan[:stages][k] = { rand_id: design.id, arm:, date: }
        prev_arm = arm["code"].to_s
        prev_date = date
      end
    end

    def treatment_event
      return @treatment_event if defined?(@treatment_event)

      form = @defn.treatment_end_ref&.split(".")&.first
      @treatment_event = form && @defn.events_using(form).first&.dig("oid")
    end

    def enroll(plan, sched, d1, roll)
      plan[:eligible] = d1
      design = subject_design(plan)
      plan[:status] = design ? "randomized" : "enrolled"
      if design
        plan[:randomized] = d1
        plan[:rand_id] = design.id
        plan[:arm] = pick_arm(design.design)
      elsif (fixed = EdcSpec::Randomizations.fixed_arm(@spec, plan[:cohort]))
        plan[:arm] = fixed
      end
      last = sched.map(&:last).max || d1
      if roll < SCREEN_FAIL + DISCONTINUE
        stop = [ last, @today ].min
        cut = d1 + @rng.rand(0..[ (stop - d1).to_i, 0 ].max)
        plan[:visits] = sched.reject { |e, _| end_events.include?(e) }.select { |_e, date| date <= cut } +
                        end_events.map { [ _1, cut ] }
        plan.merge!(status: "discontinued", ended: cut)
      elsif last <= @today
        plan[:visits] = sched
        plan.merge!(status: "completed", ended: last)
      else
        plan[:visits] = sched.select { |_e, date| date <= @today }
      end
    end

    # 予定の Visit の日付（spec の順）。window があれば起点の日 + 予定日（Day 1 が起点、Day 0 はない）+ 前後の幅のどこか。
    # 起点の日は、割付日・登録日なら Day 1、日付の項目ならその項目のフォームを使う Visit の日（まだなければ Day 1。DS-05 7.2）。
    # window のない起点の Visit（割付の Visit など）は Day 1、ほかの window のない Visit は前の Visit の 1〜4 週後
    def schedule(d1)
      dates = {}
      prev = nil
      scheduled_events.map do |e|
        w = e["window"]
        date = if w
                 base = (anchor_event(w["anchor"]) && dates[anchor_event(w["anchor"])]) || d1
                 t = w["target_day"].to_i
                 base + (t.negative? ? t : t - 1) + @rng.rand(-w["minus"].to_i..w["plus"].to_i)
        elsif stage_triggers.include?(e["oid"]) && prev
                 prev + @rng.rand(7..28)
        elsif anchors.include?(e["oid"]) || triggers.include?(e["oid"]) || prev.nil?
                 d1
        else
                 prev + @rng.rand(7..28)
        end
        dates[e["oid"]] = date
        prev = [ prev, date ].compact.max
        [ e["oid"], date ]
      end
    end

    def follow_ups(ended)
      follow_up_events.flat_map do |e|
        step = e.dig("window", "interval_days") || FOLLOW_UP_DAYS
        max = e["repeating"] == true ? (e["max_repeats"] || 20) : 1
        (1..max).map { |n| [ e["oid"], ended + (step * n), n ] }.take_while { |_e, date, _n| date <= @today }
      end
    end

    def scheduled_events = @scheduled_events ||= live_events.select { _1["type"] == "scheduled" }
    def follow_up_events = live_events.select { _1["type"] == "follow_up" }
    def live_events = @defn.events.reject { _1.key?("retired") }
    def anchors = @anchors ||= scheduled_events.filter_map { anchor_event(_1.dig("window", "anchor")) }.to_set

    # ウィンドウの起点の日を決める Visit（割付日は割付の Visit（2 段目からはその段の割付の Visit）、日付の項目はそのフォームを使う
    # Visit、登録日は nil）
    def anchor_event(ref)
      if (k = EdcSpec::Randomizations.rand_date_stage(ref))
        return k == 1 ? trigger : @designs.find { _1.stage == k }&.trigger_event
      end
      return nil if ref.nil? || ref.start_with?("SYS.")

      @defn.events_using(ref.split(".").first).first&.dig("oid")
    end
    # 割付の Visit（群ごとの割付は割付の Visit のどれでも Day 1。割付日の起点は最初の割付の Visit）。2 段目からの割付の Visit は別
    def trigger = triggers.first
    def triggers = @triggers ||= @designs.select { _1.stage == 1 }.map(&:trigger_event).uniq
    def stage_triggers = @stage_triggers ||= (@designs.reject { _1.stage == 1 }.map(&:trigger_event).uniq - triggers)

    # 症例の割付（割付が 1 つの試験はすべての症例、群ごとの割付は群の割付。割付のない群は nil）
    def subject_design(plan) = @cohort_item ? EdcSpec::Randomizations.for_cohort(@spec, plan[:cohort]) : @designs.find { _1.stage == 1 }

    # 群ごとの割付の症例の群（群の項目の選択肢から。割付が 1 つの試験は nil）
    def pick_cohort
      return nil unless @cohort_item

      form_oid, item_oid = @cohort_item.split(".", 2)
      item = @defn.item(form_oid, item_oid)
      item ? choices(item).sample(random: @cohort_rng) : nil
    end

    # 中止の Visit: window のある最後の Visit より後にある、window のない予定の Visit（治療終了時など）
    def end_events
      @end_events ||= begin
        last = scheduled_events.rindex { _1["window"] }
        scheduled_events.each_with_index.select { |e, i| !e["window"] && (last.nil? || i > last) && !anchors.include?(e["oid"]) && !triggers.include?(e["oid"]) &&
                                                                   !stage_triggers.include?(e["oid"]) }
                        .map { _1.first["oid"] }
      end
    end

    def pick_arm(design, rng = @rng)
      list = Array(design["arms"])
      total = list.sum { (_1["ratio"] || 1).to_i }
      r = rng.rand(total)
      list.each do |a|
        r -= (a["ratio"] || 1).to_i
        return a if r.negative?
      end
      list.last
    end

    def subject_row(site, subject_no, plan)
      {
        "site_code" => site, "subject_no" => subject_no, "status" => plan[:status], "is_test" => false,
        "enrolled_on" => plan[:first], "eligibility_confirmed_on" => plan[:eligible], "randomized_on" => plan[:randomized],
        "treatment_ended_on" => plan[:treatment_ended], "ended_on" => plan[:ended], "consent_withdrawn_on" => nil, "withdrawal_data_use" => nil, "excluded" => false,
        "arm_code" => plan[:arm] && plan[:arm]["code"].to_s, "arm" => plan[:arm] && text(plan[:arm]["name"]), "rand_id" => plan[:rand_id],
        "rand_dates" => plan[:stages].to_h { |k, s| [ k.to_s, s[:date] ] }
      }.merge(plan[:stages].each_with_object({}) do |(k, s), h|
        h.merge!("arm_code#{k}" => s[:arm]["code"].to_s, "arm#{k}" => text(s[:arm]["name"]), "rand_id#{k}" => s[:rand_id])
      end)
    end

    # ---------------------------------------------------------------- フォームの値
    def fill(site, subject_no, plan)
      store = {}
      visits = plan[:visits].map { |e, date, n| [ e, n || 1, date ] }
      visits += @defn.auto_open_events.map { [ _1, 1, plan[:first] ] }
      visits.sort_by { |e, n, date| [ date, event_index(e), n ] }.each do |event_oid, repeat_no, date|
        log = @defn.event(event_oid)["type"] == "log"
        forms = @defn.event_forms(event_oid).reject(&:last).map(&:first)
        # 同じ Visit のほかのフォームを参照できるよう、先に Visit の全部のフォームの生の値を置いてから、spec の順に仕上げる
        forms.each { |f| store[[ event_oid, repeat_no, f ]] = form_rows(f, log, date, plan) }
        forms.each do |form_oid|
          rows, status = finish_form(form_oid, [ event_oid, repeat_no ], store[[ event_oid, repeat_no, form_oid ]], store, plan)
          store[[ event_oid, repeat_no, form_oid ]] = rows
          emit(site, subject_no, event_oid, repeat_no, form_oid, status, rows, date)
        end
      end
    end

    # 生の値（欠測を混ぜた後。表示の条件・自動計算の前）。{ group => [{ row_no:, values: { item => { value:, state: } } }] }
    def form_rows(form_oid, log, date, plan)
      @defn.form(form_oid)["item_groups"].to_h do |g|
        count = g["repeating"] == true ? @rng.rand(ROWS) : 1
        rows = (1..count).map do |n|
          dates = log ? log_dates(plan) : nil
          values = {}
          g["items"].each do |spec_item|
            item = @defn.item(form_oid, spec_item["oid"])
            next if item.retired? || item.derivation

            missing = missing_cell
            missing = nil if kept_refs.include?(item.key) # 症例の日付と予定の起点の項目は欠測にしない
            cell = missing || { value: cohort_value(item, plan) || end_reason(item, plan) || raw_value(item, date, dates), state: "value" }
            values[item.oid] = cell unless cell[:value].nil? && cell[:state] != "not_done"
          end
          { row_no: n, values: }
        end
        [ g["oid"], rows ]
      end
    end

    # 欠測にしない項目: 症例の状態と日付を決める項目（DS-05 4.2）と、Visit の予定の起点の項目（DS-05 7.2）
    def kept_refs
      @kept_refs ||= begin
        o = @defn.observation_end || {}
        anchors = @defn.events.filter_map { _1.dig("window", "anchor") }.reject { _1.start_with?("SYS.") }
        ([ @defn.consent_date_ref, @defn.treatment_end_ref, o["date"], o["reason"], o["withdrawal_date"], @cohort_item ] + anchors).compact.to_set
      end
    end

    # 群の項目の値は症例の群（群ごとの割付）
    def cohort_value(item, plan) = @cohort_item && item.key == @cohort_item ? plan[:cohort] : nil

    def missing_cell
      return nil unless @rng.rand < @missing

      @rng.rand < 0.5 ? { value: nil, state: "blank" } : { value: nil, state: "not_done" }
    end

    # log のフォームの 1 行の日付の並び（登録から終了又は作成日まで。同じ行の後の日付は前の日付の 0〜60 日後）。呼ぶたびに次の日付
    def log_dates(plan)
      last = [ plan[:ended] || @today, @today ].min
      current = nil
      lambda do
        current = current ? [ current + @rng.rand(0..60), last ].min : plan[:first] + @rng.rand(0..[ (last - plan[:first]).to_i, 0 ].max)
      end
    end

    def raw_value(item, date, dates)
      case item.data_type
      when "text" then text_value(item)
      when "integer" then integer_value(item)
      when "float" then float_value(item)
      when "date" then day_for(item, date, dates).iso8601
      when "partial_date" then partial(item, day_for(item, date, dates))
      when "datetime" then format("%sT%02d:%02d", day_for(item, date, dates).iso8601, @rng.rand(8..17), @rng.rand(60))
      when "time" then format("%02d:%02d", @rng.rand(8..17), @rng.rand(60))
      when "single_choice" then choices(item).sample(random: @rng)
      when "multi_choice"
        list = choices(item)
        list.sample(@rng.rand(1..[ list.size, 3 ].min), random: @rng).join(",") if list.any?
      end
    end

    # 観察終了の終了理由（spec の observation_end の reason。DS-05 4.2）は症例の状態に合わせる（完了は completed のコード、中止はほかのコード）
    def end_reason(item, plan)
      o = @defn.observation_end
      return nil unless o && item.key == o["reason"] && %w[completed discontinued].include?(plan[:status])

      done = Array(o["completed"]).map(&:to_s)
      (plan[:status] == "completed" ? choices(item) & done : choices(item) - done).sample(random: @rng)
    end

    def day_for(item, date, dates)
      return (date << (12 * @rng.rand(BIRTH_AGES))) - @rng.rand(365) if @births.include?(item.key)

      dates ? dates.call : date
    end

    # 部分日付: 1 割は日を不明に、month_day の項目は 3% を年だけに
    def partial(item, day)
      r = @rng.rand
      return format("%04d", day.year) if item.spec["allow_unknown"] == "month_day" && r < 0.03
      return format("%04d-%02d", day.year, day.month) if r < 0.10

      day.iso8601
    end

    def text_value(item)
      n = (@text_no[item.key] += 1)
      limit = [ item.spec["length"] || DataCapture::Normalize::MAX_TEXT, DataCapture::Normalize::MAX_TEXT ].min
      "#{text(item.spec['label'])} #{n}"[0, limit].strip
    end

    # 範囲があれば中央のまわり（幅の 1/8 を標準偏差にした正規分布。範囲で切る）、なければ 0〜100
    def number(item)
      range = item.spec["range"] || {}
      lo = range["min"]&.to_f
      hi = range["max"]&.to_f
      return @rng.rand * 100 if lo.nil? && hi.nil?

      lo ||= hi - 100
      hi ||= lo + 100
      mid = (lo + hi) / 2
      sd = (hi - lo) / 8
      z = Math.sqrt(-2 * Math.log(1 - @rng.rand)) * Math.cos(2 * Math::PI * @rng.rand)
      (mid + z * sd).clamp(lo, hi)
    end

    def integer_value(item)
      range = item.spec["range"] || {}
      v = number(item).round
      v = [ v, range["min"].ceil ].max if range["min"]
      v = [ v, range["max"].floor ].min if range["max"]
      v.to_s
    end

    def float_value(item)
      digits = item.spec["significant_digits"] || 1
      range = item.spec["range"] || {}
      v = BigDecimal(number(item).to_s).round(digits, :half_even)
      v = BigDecimal(range["min"].to_s) if range["min"] && v < BigDecimal(range["min"].to_s)
      v = BigDecimal(range["max"].to_s) if range["max"] && v > BigDecimal(range["max"].to_s)
      DataCapture::Logic.decimal_text(v, digits)
    end

    def choices(item) = @defn.codes(item.codelist).reject { _1["retired"] }.map { _1["code"] }

    # 表示の条件・自動計算（画面と同じ DataCapture::Logic）と正規化。空の行は除いて番号を詰める。[rows, フォームの入力状態]
    def finish_form(form_oid, visit, rows, store, plan)
      result = DataCapture::Logic.evaluate(defn: @defn, form_oid:, rows:, context: context(form_oid, visit, store, plan))
      complete = true
      out = rows.to_h do |g, list|
        kept = list.filter_map do |r|
          values = {}
          @defn.form(form_oid)["item_groups"].find { _1["oid"] == g }["items"].each do |spec_item|
            item = @defn.item(form_oid, spec_item["oid"])
            next if item.retired?

            key = DataCapture::Logic.cell_key(g, r[:row_no], item.oid)
            next if result.hidden?(key)

            cell = final_cell(item, r[:values][item.oid], result.derived, key)
            complete = false if cell.nil? && item.required? && !item.derivation
            values[item.oid] = cell if cell
          end
          values.empty? ? nil : values
        end
        [ g, kept.each_with_index.map { |values, i| { row_no: i + 1, values: } } ]
      end
      [ out, complete ? "complete" : "in_progress" ]
    end

    def final_cell(item, cell, derived, key)
      if item.derivation
        v = derived[key] or return nil
        return { value: v.value, state: "value", source: "derived" }
      end
      return nil if cell.nil?
      return { value: nil, state: "not_done", source: "entry" } if cell[:state] == "not_done"

      value, error = DataCapture::Normalize.call(item, @defn, cell[:value])
      error || value.nil? ? nil : { value: value.value, state: "value", source: "entry" }
    end

    # 表示の条件・自動計算が参照する、ほかのフォームの値と SYS.*（DataCapture::FormState と同じ解決。先に作ったフォームの値だけ）
    def context(form_oid, visit, store, plan)
      DataCapture::Logic.external_refs(@defn, form_oid).to_h do |ref|
        value = case ref
        when "SYS.ENRLDT" then plan[:first].iso8601
        when "SYS.RANDDT" then plan[:randomized]&.iso8601
        when /\ASYS\.RANDDT([2-5])\z/ then plan[:stages][Regexp.last_match(1).to_i]&.dig(:date)&.iso8601
        else resolve(ref, visit, store)
        end
        [ ref, value ]
      end
    end

    def resolve(ref, (event_oid, repeat_no), store)
      base, at = ref.split("@", 2)
      f, i = base.split(".", 2)
      item = @defn.item(f, i) or return nil
      rows = if at
               store[[ at, 1, f ]]
      elsif @defn.event_forms(event_oid).any? { |ef, _| ef == f }
               store[[ event_oid, repeat_no, f ]]
      else
               using = @defn.events_using(f)
               store[[ using.first["oid"], 1, f ]] if using.size == 1 && using.first["repeating"] != true
      end
      values = Array(rows&.dig(item.group_oid)).map { |r| DataCapture::Logic.typed(item, @defn, r[:values][i]) }
      item.repeating ? values : values.first
    end

    def emit(site, subject_no, event_oid, repeat_no, form_oid, status, rows, date)
      event = @defn.event(event_oid)
      at = entered_at(date)
      rows.each do |g, list|
        list.each do |r|
          r[:values].each do |item_oid, cell|
            item = @defn.item(form_oid, item_oid)
            @rows[form_oid] << {
              "site_code" => site, "subject_no" => subject_no, "excluded" => false, "event_oid" => event_oid,
              "visitnum" => event["visitnum"], "repeat_no" => repeat_no, "dataset" => @dataset_of[[ form_oid, g ]],
              "form_oid" => form_oid, "form_status" => status, "group_oid" => g, "row_no" => r[:row_no], "row_removed" => false,
              "item_oid" => item_oid, "data_type" => item.data_type, "state" => cell[:state], "value" => cell[:value], "masked" => false,
              "source" => cell[:source], "version" => 1, "entered_by" => ENTERED_BY, "entered_at" => at, "updated_by" => ENTERED_BY,
              "updated_at" => at
            }
          end
        end
      end
    end

    # 入力日時: その日の 9〜18 時（抽出時点より後にはしない）
    def entered_at(date)
      t = @tz.local(date.year, date.month, date.day, @rng.rand(9..17), @rng.rand(60), @rng.rand(60))
      [ t, @now ].min
    end

    # 出力の並び（export_item_rows と同じ: 施設・症例・Visit 番号（ないものは後）・Visit・回・フォーム・グループ・行・項目の順）
    def row_order(r)
      [ r["site_code"], r["subject_no"], r["visitnum"].nil? ? 1 : 0, r["visitnum"].to_f, r["event_oid"], r["repeat_no"], r["form_oid"],
        r["group_oid"], r["row_no"], item_index(r["form_oid"], r["group_oid"], r["item_oid"]) ]
    end

    def item_index(form_oid, group_oid, item_oid)
      @item_index ||= {}
      @item_index[[ form_oid, group_oid, item_oid ]] ||= begin
        groups = @defn.form(form_oid)["item_groups"]
        gi = groups.index { _1["oid"] == group_oid }
        [ gi, groups[gi]["items"].index { _1["oid"] == item_oid } ]
      end
    end

    def event_index(oid) = (@event_index ||= @defn.events.each_with_index.to_h { |e, i| [ e["oid"], i ] })[oid] || 0

    # 生年月日の項目: 自動計算の age() の最初の引数か、OID が BRTH で始まる日付の項目
    def birth_items
      refs = @defn.spec["forms"].to_a.flat_map { |f| f["item_groups"].flat_map { |g| g["items"].filter_map { _1["derivation"] } } }
                  .flat_map { _1.scan(AGE_REF).flatten }
      named = @defn.spec["forms"].to_a.flat_map do |f|
        f["item_groups"].flat_map { |g| g["items"].select { _1["oid"].start_with?("BRTH") }.map { |i| "#{f['oid']}.#{i['oid']}" } }
      end
      (refs + named).to_set
    end

    def text(value)
      return value.to_s unless value.is_a?(Hash)

      value[@lang].presence || value["ja"].presence || value["en"].to_s
    end
  end
end
