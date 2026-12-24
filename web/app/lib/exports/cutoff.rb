# frozen_string_literal: true

module Exports
  # データの出力のカットオフ（DS-12 決定 24、6.8）。DB の値は変えず、DB の関数が返した行（export_subject_rows・export_item_rows の形）を
  # カットオフの日の時点の形に直す。日付はどれも臨床の日付で、カットオフの日を含む（日付 <= カットオフなら含める）。
  #
  #   cut = Cutoff.new(spec:, datasets:, date: "2026-06-30")
  #   subjects = cut.subjects(rows)                 # 登録日がカットオフより後の症例を外し、後の日付を空にして状態をその時点に戻す
  #   cut.prepare(forms) { |form_oid| rows }        # Visit（回）の日付を集める（基準の日付を持つフォームを 1 回ずつ読む）
  #   rows = cut.rows(rows)                         # 1 つのフォームの行・値を選んで直す（直した値に "cut"、継続中の行に "cut_ongoing" の印）
  #   cut.each_row(rows) { |row| ... }              # 同じことを Visit（回）ごとに読みながら行う（全件をメモリに置かない。ブロックなしは Enumerator）
  #   cut.columns(dataset, after)                   # 横持ちに足す列（CUTONGO・CUTITEMS。after は今の最後の列の番号）
  #   cut.summary / cut.warnings                    # manifest の cutoff と警告
  #
  # 項目の日付（決定 24、2026-12-14 のユーザーの選択）:
  # - 基準の日付（spec の項目の cutoff_date）に対応する項目は、cutoff_date: {items: [...]} に並べた項目と自分。ほかの項目は
  #   データセットの基準の日付（cutoff_date: true）に対応する。日付が空なら次（データセットの基準の日付 → Visit の日付）を使う
  # - 基準の日付のないデータセットは Visit（回）の日付 = 同じ Visit の繰り返さないデータセットの基準の日付のうちいちばん早い日
  #   （繰り返すデータセットの基準の日付が空なら Visit の日付は使わず、含めて警告に数える）
  # - 部分日付は最も早い日で比べる。日付がなければ含めて警告に数える
  # - 日付がカットオフより後の値は空にする。データセットの行の値がすべて後なら行ごと外す
  # - 含めた行の終了の日付（cutoff_end）がカットオフより後なら、空にして継続中の印を付け、set の項目を置き換える
  class Cutoff
    include Exports::Truthy

    DATE_TYPES = %w[date partial_date datetime].freeze
    PARTIAL = /\A(\d{4})(?:-(\d{2}))?(?:-(\d{2}))?/
    COUNTS = %w[rows_excluded values_blanked rows_ongoing values_replaced].freeze
    # 横持ちに足す列の名前とラベル（版の詳細のフォームの「共通の列」も使う。StudyBuild::SpecView）
    ONGOING_COLUMN = [ "CUTONGO", "カットオフの時点で継続中", "Ongoing at Cutoff" ].freeze
    ITEMS_COLUMN = [ "CUTITEMS", "カットオフで直した項目", "Items Changed by Cutoff" ].freeze
    Meta = Data.define(:repeating, :default, :owner, :dates, :ends, :types)

    attr_reader :date, :warnings

    def initialize(spec:, datasets:, date:)
      @date = Date.iso8601(date.to_s)
      @spec = spec
      @datasets = datasets
      @meta = datasets.to_h { [ _1["dataset"], meta(_1) ] }
      @visit_dates = {}
      @excluded = Set.new
      @counts = Hash.new { |h, k| h[k] = COUNTS.index_with(0) }
      @no_date = Hash.new(0)
      @partial = Hash.new(0)
      @subjects = { "excluded" => 0, "rolled_back" => 0 }
      @warnings = []
    end

    # 印を付けた基準の日付があるか（なければすべての行を日付なしで含める）
    def marked? = @meta.values.any? { _1.dates.any? }

    # ------------------------------------------------------------ 症例（決定 24。2026-12-14 のユーザーの選択: カットオフの時点に戻す）
    def subjects(rows)
      rows.filter_map do |r|
        if after?(day(r["enrolled_on"]))
          @excluded << r.values_at("site_code", "subject_no")
          @subjects["excluded"] += 1
          next
        end
        rollback(r)
      end
    end

    # 適格性確認日・割付日・治療終了日・観察終了日がカットオフより後なら空にし、状態をその時点のものに戻す。同意撤回と除外の印は今のまま。
    # 2 段目からの割付日（rand_dates。DS-09 決定 23）もカットオフより後の段を除く（その段の群の列もキーオープンの出力に足さない）
    def rollback(r)
      out = r.dup
      %w[eligibility_confirmed_on randomized_on treatment_ended_on ended_on].each { |k| out[k] = nil if after?(day(r[k])) }
      dates = DataFiles.rand_dates(r)
      kept = dates.reject { |_k, v| after?(day(v)) }
      out["rand_dates"] = kept if kept.size < dates.size
      out["status"] = status_at(r["status"], out)
      @subjects["rolled_back"] += 1 if out != r
      out
    end

    def status_at(status, out)
      return status if day(out["ended_on"])
      return "treatment_ended" if day(out["treatment_ended_on"])
      return "randomized" if day(out["randomized_on"])

      day(out["eligibility_confirmed_on"]) ? "enrolled" : "screening"
    end

    # ------------------------------------------------------------ Visit の日付
    # 繰り返さないデータセットに基準の日付があるフォーム
    def date_forms = @datasets.select { !truthy(_1["repeating"]) && @meta[_1["dataset"]].dates.any? }.map { _1["form_oid"] }.uniq

    def prepare(forms = date_forms)
      forms.each do |form_oid|
        yield(form_oid).each do |r|
          m = @meta[r["dataset"]]
          next if m.nil? || m.repeating || !m.dates.include?(r["item_oid"])

          d = lo(value(r))
          next unless d

          key = visit_key(r)
          @visit_dates[key] = [ @visit_dates[key], d ].compact.min
        end
      end
    end

    # ------------------------------------------------------------ 行と値
    def rows(rows) = each_row(rows).to_a

    def each_row(rows, &block)
      return enum_for(:each_row, rows) unless block

      rows.chunk_while { |a, b| visit_key(a) == visit_key(b) }.each do |bucket|
        next if @excluded.include?(bucket.first.values_at("site_code", "subject_no"))

        cut_visit(bucket).each(&block)
      end
    end

    # 横持ちに足す列（COLUMNS.csv と同じ形）。CUTONGO は終了の日付があるデータセットだけ
    def columns(dataset, after)
      m = @meta.fetch(dataset)
      ids = m.types.keys
      cols = []
      cols << [ *ONGOING_COLUMN, 1 ] if m.ends.any?
      cols << [ *ITEMS_COLUMN, self.class.items_length(ids) ]
      cols.each_with_index.map do |(name, ja, en, len), i|
        { "dataset" => dataset, "seq" => after + i + 1, "name" => name, "item_oid" => nil, "group_oid" => nil, "data_type" => nil,
          "label_ja" => ja, "label_en" => en, "sas_type" => "char", "sas_length" => len, "codelist" => nil,
          "sas_format" => nil, "identifiable" => false }
      end
    end

    # CUTITEMS の長さ: データセットの項目 OID をカンマでつないだ長さ（NOTDONE と同じ）
    def self.items_length(ids) = [ ids.sum(&:bytesize) + ids.size - 1, 1 ].max

    # 終了の日付（cutoff_end）として扱う項目か（日付の型だけ）。CUTONGO はこの項目があるデータセットだけ
    def self.end_item?(item) = item["cutoff_end"] ? DATE_TYPES.include?(item["data_type"]) : false

    def summary
      { "date" => @date.iso8601, "subjects_excluded" => @subjects["excluded"], "subjects_rolled_back" => @subjects["rolled_back"],
        "datasets" => @datasets.map { |d| { "dataset" => d["dataset"], **@counts[d["dataset"]] } }
                               .reject { |h| COUNTS.all? { h[_1].zero? } } }
    end

    # 件数の警告（manifest）。数えるのは finish の後
    def finish
      @warnings << { "kind" => "cutoff_unmarked", "count" => 0 } unless marked?
      @no_date.each { |ds, n| @warnings << { "kind" => "cutoff_no_date", "dataset" => ds, "count" => n } }
      @partial.each { |ds, n| @warnings << { "kind" => "cutoff_partial", "dataset" => ds, "count" => n } }
      self
    end

    private

    def meta(d)
      form = Array(@spec["forms"]).find { _1["oid"] == d["form_oid"] } || { "item_groups" => [] }
      groups = Array(d["group_oids"]).then { _1.is_a?(String) ? _1.split : _1 }
      items = form["item_groups"].select { groups.include?(_1["oid"]) }.flat_map { |g| g["items"].map { [ g["oid"], _1 ] } }
      owner = {}
      dates = []
      ends = {}
      default = nil
      items.each do |_, it|
        cd = it["cutoff_date"]
        if cd && DATE_TYPES.include?(it["data_type"])
          dates << it["oid"]
          if cd.is_a?(Hash)
            owner[it["oid"]] = it["oid"]
            Array(cd["items"]).each { owner[_1] ||= it["oid"] }
          else
            default ||= it["oid"]
          end
        end
        ce = it["cutoff_end"]
        ends[it["oid"]] = (ce.is_a?(Hash) ? ce["set"] : nil) || {} if self.class.end_item?(it)
      end
      Meta.new(repeating: truthy(d["repeating"]), default:, owner:, dates:, ends:, types: items.to_h { |_, it| [ it["oid"], it["data_type"] ] })
    end

    # 1 つの Visit（回）のフォームの行。行の並び（DB の並び）は変えず、外した行を抜き、作った行はその行の最後の値の後に置く
    def cut_visit(bucket)
      visit_date = @visit_dates[visit_key(bucket.first)]
      done = {}.compare_by_identity
      bucket.group_by { _1["dataset"] }.each do |ds, rs|
        m = @meta[ds]
        next if m.nil? # データセットのない行（spec にない項目）はそのまま

        units = m.repeating ? rs.group_by { _1["row_no"].to_i }.values : [ rs ]
        units.each do |unit|
          out = cut_unit(ds, m, unit, visit_date)
          unit.each_with_index { |r, i| done[r] = out.empty? ? [] : [ out[i] ] }
          done[unit.last] += out.drop(unit.size)
        end
      end
      bucket.flat_map { done.fetch(_1, [ _1 ]) }
    end

    # 1 行（データセットの行）。値を選び、すべて後なら行ごと外す。含めたら終了の日付を見る
    def cut_unit(ds, m, unit, visit_date)
      own = unit.select { m.dates.include?(_1["item_oid"]) }.to_h { [ _1["item_oid"], value(_1) ] }
      no_date = false
      ambiguous = false
      rows = unit.map do |r|
        d = governing(m, r["item_oid"], own, visit_date)
        no_date ||= d.nil?
        ambiguous ||= straddle?(d)
        next r unless after?(lo(d))

        r.merge("value" => nil, "cut" => true, "out" => true)
      end
      if rows.all? { _1["out"] }
        @counts[ds]["rows_excluded"] += 1
        return []
      end
      ambiguous ||= m.ends.keys.any? { |e| straddle?(rows.find { _1["item_oid"] == e && !_1["cut"] }&.then { value(_1) }) }
      @no_date[ds] += 1 if no_date
      @partial[ds] += 1 if ambiguous
      @counts[ds]["values_blanked"] += rows.count { _1["out"] }
      ended(ds, m, rows.map { _1.except("out") })
    end

    # 項目の日付: 対応を書いた基準の日付 → データセットの基準の日付 → Visit の日付（繰り返すデータセットで基準の日付が空なら使わない）
    def governing(m, item_oid, own, visit_date)
      d = own[m.owner[item_oid]] if m.owner[item_oid]
      return d if d

      d = own[m.default] if m.default
      return d if d
      return nil if m.repeating && m.default

      visit_date&.iso8601
    end

    def ended(ds, m, rows)
      ongoing = false
      m.ends.each do |end_oid, set|
        r = rows.find { _1["item_oid"] == end_oid && !_1["cut"] }
        next unless r && (d = value(r)) && after?(lo(d))

        ongoing = true
        rows = rows.map { _1.equal?(r) ? r.merge("value" => nil, "cut" => true) : _1 }
        set.each do |oid, v|
          @counts[ds]["values_replaced"] += 1
          i = rows.index { _1["item_oid"] == oid }
          if i then rows[i] = rows[i].merge("state" => "value", "value" => v.to_s, "cut" => true)
          else rows << synthetic(r, oid, v, m)
          end
        end
      end
      return rows unless ongoing

      @counts[ds]["rows_ongoing"] += 1
      rows.map { _1.merge("cut_ongoing" => true) }
    end

    # 置き換える項目の行が DB にないとき（未入力）に作る行。記録の列は空、発生源は cutoff
    def synthetic(base, oid, v, m)
      base.merge("item_oid" => oid, "data_type" => m.types[oid], "state" => "value", "value" => v.to_s, "masked" => false,
                 "source" => "cutoff", "version" => nil, "entered_by" => nil, "entered_at" => nil, "updated_by" => nil,
                 "updated_at" => nil, "cut" => true)
    end

    def visit_key(r) = r.values_at("site_code", "subject_no", "event_oid", "repeat_no")
    def value(r) = r["state"] == "value" ? r["value"].presence : nil

    # 部分日付・日時の最も早い日と最も遅い日
    def lo(text) = range(text)&.first
    def straddle?(text) = (r = range(text)) && r.first <= @date && r.last > @date

    def range(text)
      m = PARTIAL.match(text.to_s) or return nil
      y = m[1].to_i
      return [ Date.new(y, 1, 1), Date.new(y, 12, 31) ] unless m[2]

      mo = m[2].to_i
      return [ Date.new(y, mo, 1), Date.new(y, mo, -1) ] unless m[3]

      d = Date.new(y, mo, m[3].to_i)
      [ d, d ]
    rescue Date::Error
      nil
    end

    def after?(d) = !d.nil? && d > @date

    def day(v)
      return v if v.is_a?(Date)

      v.present? ? Date.iso8601(v.to_s[0, 10]) : nil
    end
  end
end
