# frozen_string_literal: true

require "fileutils"

module Exports
  # データの出力の CSV（DS-12 4.2・6 章）を一時のフォルダに書く。行は DB の関数（export_subject_rows・export_item_rows）の形の Hash で受け取る
  # （ダミーデータも同じ形の行を渡す）:
  #
  #   csv/wide/<データセット>.csv … 横持ち（6.1〜6.3。除いた行は入れない。伏せた値・未実施は空で、未実施は NOTDONE に項目 OID）
  #   csv/wide/SUBJECTS.csv       … 症例（6.5）
  #   csv/meta/DATASETS.csv・COLUMNS.csv・CODELISTS.csv … データセット・列（SAS の型・長さ・フォーマット）・コードリスト
  #   （縦持ちの csv/long/ITEMS.csv は 2026-12-14 のユーザーの決定でなくした。DS-12 6.6）
  #
  #   files = DataFiles.new(dir:, spec:, study_oid:, datasets:, columns:, encoding:, lang:, tz:).write(subjects:, items: ->(form_oid) { rows })
  #   # arms: に群（[{ code:, label: }]）を渡すと、SUBJECTS.csv に群の列 ARMCD・ARM・RANDNO（割付番号）・STRAT1…（因子ごとの水準。
  #   # factors: の因子の名前の数だけ）を足す。ダミーデータ（決定 23）はダミーの群（本当の割付ではない）、キーオープン（key_open: true。
  #   # DS-09 8.1）の後のデータの出力は本当の割付で、ラベルが変わる。行の "arm_code"・"arm"・"allocation_no"・"levels"（配列）を読む
  #   # 群の列があると、群のコードリスト CL.ARM（コード = 群のコード、表示 = ARM と同じ文字）を CODELISTS.csv の最後に足し、COLUMNS.csv と
  #   # SAS の ARMCD に書式 $CLARM を付ける（2026-12-17。#codelists は読込プログラムの書式にも使う）
  #   # fixed_only: true（群ごとの割付のキーオープンの前のデータの出力。DS-09 決定 22）は ARMCD・ARM だけを足し、割付のない群の症例の
  #   # 決まった群だけが入る（割付のある群の症例は空。RANDNO・STRAT はない）
  #   # 同じ症例の再割付（DS-09 決定 23）: spec に 2 段目からの割付があれば、RANDDT の後に段ごとの割付日 RANDDT2…（いつも。行の
  #   # "rand_dates" の { "2" => 日付 }）、群の列の後に段ごとの ARMCD2・ARM2・RANDNO2…（ダミーとキーオープンの後。行の "arm_code2"・
  #   # "arm2"・"allocation_no2"…）を足す。STRAT の番号は段をまたいで続け、群のコードリストは段ごとに CL.ARM2…（ARMCD2… の書式）
  #   # カットオフ（決定 24）は cutoff: に Cutoff を渡すと、横持ちに CUTONGO（終了の日付があるデータセットだけ）・CUTITEMS を足す
  #   # （行は呼ぶ側が Cutoff で直して渡す。直した値の "cut"、継続中の行の "cut_ongoing" の印を読む）
  #   # 入力中のデータを含める出力（決定 28）は in_progress: true で、横持ちに FORMSTAT（入力の状態。log の Visit のフォームは行の状態）を足す
  #   # => [{ path: "csv/wide/DM.csv", rows:, bytes:, sha256: }, ...]、警告は #warnings。SAS の読込プログラム（4.6）は #layout を使う
  #
  # 記録の日時は UTC の ISO 8601（ミリ秒、Z）と依頼者のタイムゾーンでの表示の 2 列。臨床の日付・日時は入力したとおりの文字（4.4）
  class DataFiles
    include Exports::Truthy

    # [名前, ラベル（日本語）, ラベル（英語）, SAS の長さ（バイト。nil は値から決める）]。すべて文字
    SUBJECT_COLUMNS = [
      [ "STUDYID", "試験 ID", "Study Identifier", nil ], [ "SITEID", "施設番号", "Site Identifier", 20 ],
      [ "SUBJID", "症例番号", "Subject Identifier", 20 ], [ "STATUS", "症例の状態", "Subject Status", 15 ],
      [ "TESTFL", "テスト症例", "Test Subject Flag", 1 ], [ "ENRLDT", "登録日", "Enrollment Date", 10 ],
      [ "ELIGDT", "適格性確認日", "Eligibility Confirmation Date", 10 ], [ "RANDDT", "割付日", "Randomization Date", 10 ],
      [ "TRTEDT", "治療終了日", "Treatment End Date", 10 ],
      [ "ENDDT", "観察終了日", "Observation End Date", 10 ], [ "WDDT", "同意撤回日", "Consent Withdrawal Date", 10 ],
      [ "WDUSE", "撤回後のデータの扱い", "Data Use after Withdrawal", 7 ],
      [ "EXCLFL", "同意撤回による除外", "Excluded by Consent Withdrawal", 1 ]
    ].freeze
    ARM_COLUMNS = [
      [ "ARMCD", "ダミーの群のコード（本当の割付ではない）", "Dummy Arm Code (not the actual assignment)", nil ],
      [ "ARM", "ダミーの群（本当の割付ではない）", "Dummy Arm (not the actual assignment)", nil ],
      [ "RANDNO", "ダミーの割付番号（本当の割付ではない）", "Dummy Allocation Number (not the actual assignment)", 20 ]
    ].freeze
    FIXED_COLUMNS = [
      [ "ARMCD", "群のコード（割付のない群だけ。割付のある群はキーオープンの後）", "Arm Code (non-randomized cohorts only; others after key open)", nil ],
      [ "ARM", "群（割付のない群だけ。割付のある群はキーオープンの後）", "Arm (non-randomized cohorts only; others after key open)", nil ]
    ].freeze
    KEY_OPEN_COLUMNS = [
      [ "ARMCD", "群のコード（キーオープン）", "Arm Code (key opened)", nil ],
      [ "ARM", "群（キーオープン）", "Arm (key opened)", nil ],
      [ "RANDNO", "割付番号", "Allocation Number", 20 ]
    ].freeze
    STRAT_LABELS = { false => [ "ダミーの割付因子の水準（本当の割付ではない）: %s", "Dummy level of randomization factor (not actual): %s" ],
                     true => [ "割付因子の水準: %s", "Level of randomization factor: %s" ] }.freeze
    # 2 段目からの割付日と群の列（%d は段。DS-09 決定 23）
    RANDDT_STAGE = [ "RANDDT%d", "%d 段目の割付日", "Stage %d Randomization Date", 10 ].freeze
    STAGE_COLUMNS = {
      false => [ [ "ARMCD%d", "%d 段目のダミーの群のコード（本当の割付ではない）", "Stage %d Dummy Arm Code (not the actual assignment)", nil ],
                 [ "ARM%d", "%d 段目のダミーの群（本当の割付ではない）", "Stage %d Dummy Arm (not the actual assignment)", nil ],
                 [ "RANDNO%d", "%d 段目のダミーの割付番号（本当の割付ではない）", "Stage %d Dummy Allocation Number (not the actual assignment)", 20 ] ],
      true => [ [ "ARMCD%d", "%d 段目の群のコード（キーオープン）", "Stage %d Arm Code (key opened)", nil ],
                [ "ARM%d", "%d 段目の群（キーオープン）", "Stage %d Arm (key opened)", nil ],
                [ "RANDNO%d", "%d 段目の割付番号", "Stage %d Allocation Number", 20 ] ]
    }.freeze
    STAGE_KEYS = { "ARMCD" => "arm_code", "ARM" => "arm", "RANDNO" => "allocation_no" }.freeze

    attr_reader :warnings

    FORMSTAT = [ "FORMSTAT", "入力の状態", "Entry Status", 11 ].freeze

    def initialize(dir:, spec:, study_oid:, datasets:, columns:, encoding:, lang:, tz:, arms: nil, factors: [], key_open: false, cutoff: nil,
                   in_progress: false, fixed_only: false)
      @dir = Pathname(dir)
      @arms = arms.presence
      @fixed_only = fixed_only
      @factors = Array(factors)
      @levels = @factors.map { [] }
      @key_open = key_open
      @cutoff = cutoff
      @spec = spec
      @later = EdcSpec::Randomizations.stages(spec) - [ 1 ]
      @study_oid = study_oid
      @datasets = datasets
      @columns = columns.group_by { _1["dataset"] }
      @columns.each { |ds, cols| cols << extra_column(ds, cols.size + 1, *FORMSTAT) } if in_progress
      @columns.each { |ds, cols| cols.concat(cutoff.columns(ds, cols.size)) } if cutoff
      @encoding = encoding
      @lang = lang
      @tz = tz
      @files = []
      @warnings = []
    end

    def write(subjects:, items:)
      write_subjects(subjects)
      forms.each { |form_oid| write_form(form_oid, items.call(form_oid)) }
      write_meta
      @files
    end

    # SAS の読込プログラム（4.6）に渡す構造: 横持ちのデータセット（ファイル・ラベル・列）と症例の表。列は COLUMNS.csv と同じ形
    def layout
      sets = @datasets.map do |d|
        { name: d["dataset"], path: "csv/wide/#{d['dataset']}.csv", label: label(d["label_ja"], d["label_en"]),
          columns: @columns.fetch(d["dataset"]).map { |c| sas_column(c["name"], label(c["label_ja"], c["label_en"]), c["sas_type"], c["sas_length"], c["sas_format"]) } }
      end
      subjects = subject_columns.map { |(name, ja, en, len)| sas_column(name, label(ja, en), "char", len || subject_length(name), subject_format(name)) }
      sets + [ { name: "SUBJECTS", path: "csv/wide/SUBJECTS.csv", label: label("症例", "Subjects"), columns: subjects } ]
    end

    # 出力のコードリスト: spec のコードリストと、群の列があれば最後に群のコードリスト（CL.ARM。2026-12-17。DS-12 6.4）。
    # CODELISTS.csv と SAS の書式（formats.sas）に使う
    def codelists = Array(@spec["codelists"]) + [ arm_codelist ].compact + stage_codelists

    private

    def forms = @datasets.map { _1["form_oid"] }.uniq

    def writer(path, header)
      full = @dir.join(path)
      FileUtils.mkdir_p(full.dirname)
      [ path, CsvWriter.new(full, header, encoding: @encoding) ]
    end

    def finish((path, w))
      result = w.close
      w.unmappable.each { |col, n| @warnings << { "kind" => "csv_unmappable", "file" => path, "column" => col, "count" => n } }
      @files << { path:, **result }
    end

    def write_subjects(rows)
      cols = subject_columns.map(&:first)
      out = writer("csv/wide/SUBJECTS.csv", cols)
      rows.each do |r|
        values = { "STUDYID" => @study_oid, "SITEID" => r["site_code"], "SUBJID" => r["subject_no"], "STATUS" => r["status"],
                   "TESTFL" => flag(r["is_test"]), "ENRLDT" => date(r["enrolled_on"]), "ELIGDT" => date(r["eligibility_confirmed_on"]),
                   "RANDDT" => date(r["randomized_on"]), "TRTEDT" => date(r["treatment_ended_on"]), "ENDDT" => date(r["ended_on"]),
                   "WDDT" => date(r["consent_withdrawn_on"]), "WDUSE" => r["withdrawal_data_use"], "EXCLFL" => flag(r["excluded"]),
                   "ARMCD" => r["arm_code"], "ARM" => r["arm"], "RANDNO" => r["allocation_no"] }
        dates = self.class.rand_dates(r)
        @later.each do |k|
          values["RANDDT#{k}"] = date(dates[k.to_s])
          STAGE_KEYS.each { |col, key| values["#{col}#{k}"] = r["#{key}#{k}"] }
        end
        if @arms && !@fixed_only
          @factors.each_index do |i|
            v = Array(r["levels"])[i]
            @levels[i] << v unless v.nil?
            values["STRAT#{i + 1}"] = v
          end
        end
        out[1] << cols.map { values[_1] }
      end
      finish(out)
    end

    # 行の段ごとの割付日（DB の jsonb は文字、ダミー・カットオフは Hash）。{ "2" => "2027-03-01" }
    def self.rand_dates(row)
      v = row["rand_dates"]
      v = JSON.parse(v) if v.is_a?(String)
      v.is_a?(Hash) ? v : {}
    end

    def subject_columns
      base = SUBJECT_COLUMNS.flat_map do |c|
        c.first == "RANDDT" ? [ c ] + @later.map { |k| stage_column(RANDDT_STAGE, k) } : [ c ]
      end
      return base unless @arms
      return base + FIXED_COLUMNS if @fixed_only

      ja, en = STRAT_LABELS.fetch(@key_open)
      strata = @factors.each_with_index.map { |(f_ja, f_en), i| [ "STRAT#{i + 1}", format(ja, f_ja), format(en, f_en), nil ] }
      stages = @later.flat_map { |k| STAGE_COLUMNS.fetch(@key_open).map { stage_column(_1, k) } }
      base + (@key_open ? KEY_OPEN_COLUMNS : ARM_COLUMNS) + stages + strata
    end

    def stage_column((name, ja, en, len), stage) = [ format(name, stage), format(ja, stage), format(en, stage), len ]

    # 横持ちに足す列（COLUMNS.csv と同じ形。項目ではない文字の列）
    def extra_column(dataset, seq, name, ja, en, len)
      { "dataset" => dataset, "seq" => seq, "name" => name, "item_oid" => nil, "group_oid" => nil, "data_type" => nil,
        "label_ja" => ja, "label_en" => en, "sas_type" => "char", "sas_length" => len, "codelist" => nil,
        "sas_format" => nil, "identifiable" => false }
    end

    def sas_column(name, label, type, length, format) = { name:, label:, type:, length: length.to_i, format: format.presence }

    # 値から決める症例の列の長さ（バイト。依頼の文字コードで数える）
    def subject_length(name)
      values = case name
      when "STUDYID" then [ @study_oid ]
      when "ARMCD" then Array(@arms).map { _1[:code] }
      when "ARM" then Array(@arms).map { _1[:label] }
      when /\AARMCD([2-5])\z/ then stage_arms(Regexp.last_match(1).to_i).map { _1[:code] }
      when /\AARM([2-5])\z/ then stage_arms(Regexp.last_match(1).to_i).map { _1[:label] }
      when /\ASTRAT(\d+)\z/ then levels_of(Regexp.last_match(1).to_i - 1)
      end
      [ Array(values).map { CsvWriter.encoded(_1.to_s, @encoding).bytesize }.max.to_i, 1 ].max
    end

    # 層の列の長さは書いた値から（write_subjects の後に layout を呼ぶ）
    def levels_of(index) = @levels.fetch(index, []).uniq

    # 1 フォームの行（症例・Visit・回・フォームの順に並ぶ）を、フォームの中身（症例 × Visit × 回）ごとに集めて横持ちに書く
    def write_form(form_oid, rows)
      sets = @datasets.select { _1["form_oid"] == form_oid }
      outs = sets.to_h { |d| [ d["dataset"], writer("csv/wide/#{d['dataset']}.csv", @columns.fetch(d["dataset"]).map { _1["name"] }) ] }
      current = nil
      bucket = []
      rows.each do |r|
        key = r.values_at("site_code", "subject_no", "event_oid", "repeat_no")
        if key != current
          flush(sets, outs, bucket)
          bucket = []
          current = key
        end
        bucket << r
      end
      flush(sets, outs, bucket)
      outs.each_value { finish(_1) }
    end

    def flush(sets, outs, bucket)
      return if bucket.empty?

      live = bucket.reject { truthy(_1["row_removed"]) || _1["dataset"].nil? }
      sets.each do |d|
        mine = live.select { _1["dataset"] == d["dataset"] }
        next if mine.empty?

        if truthy(d["repeating"])
          mine.group_by { _1["row_no"].to_i }.sort.each { |row_no, rs| outs[d["dataset"]][1] << wide_row(d, rs, row_no) }
        else
          outs[d["dataset"]][1] << wide_row(d, mine, nil)
        end
      end
    end

    def wide_row(d, rows, row_no)
      first = rows.first
      by_item = rows.index_by { _1["item_oid"] }
      notdone = []
      cut = []
      @columns.fetch(d["dataset"]).map do |c|
        case c["name"]
        when "STUDYID" then @study_oid
        when "SITEID" then first["site_code"]
        when "SUBJID" then first["subject_no"]
        when "EXCLFL" then flag(first["excluded"])
        when "VISIT" then first["event_oid"]
        when "VISITNUM" then number(first["visitnum"])
        when "VISITREP" then first["repeat_no"]
        when "IGSEQ" then row_no
        when "NOTDONE" then notdone.join(",").presence
        when "FORMSTAT" then first["form_status"]
        when "CUTONGO" then flag(rows.any? { _1["cut_ongoing"] })
        when "CUTITEMS" then cut.join(",").presence
        else
          r = by_item[c["item_oid"]]
          cut << c["item_oid"] if r&.dig("cut")
          notdone << c["item_oid"] if r && r["state"] == "not_done" && !r["cut"]
          r && r["state"] == "value" && !truthy(r["masked"]) ? r["value"] : nil
        end
      end
    end

    def write_meta
      ds = writer("csv/meta/DATASETS.csv", %w[DATASET SEQ FORM GROUPS REPEATING LABEL])
      @datasets.each do |d|
        ds[1] << [ d["dataset"], d["seq"], d["form_oid"], Array(d["group_oids"]).join(" "), flag(d["repeating"]), label(d["label_ja"], d["label_en"]) ]
      end
      finish(ds)
      write_columns
      write_codelists
    end

    def write_columns
      out = writer("csv/meta/COLUMNS.csv", %w[DATASET SEQ NAME ITEMOID IGOID DATATYPE LABEL SASTYPE SASLEN CODELIST SASFMT IDENTFL])
      @datasets.each do |d|
        @columns.fetch(d["dataset"]).each do |c|
          out[1] << [ c["dataset"], c["seq"], c["name"], c["item_oid"], c["group_oid"], c["data_type"], label(c["label_ja"], c["label_en"]),
                      c["sas_type"], c["sas_length"], c["codelist"], c["sas_format"], flag(c["identifiable"]) ]
        end
      end
      subject_columns.each_with_index do |(col, ja, en, len), i|
        out[1] << [ "SUBJECTS", i + 1, col, nil, nil, nil, label(ja, en), "char", len || subject_length(col), subject_codelist(col)&.dig("oid"),
                    subject_format(col), nil ]
      end
      finish(out)
    end

    def write_codelists
      out = writer("csv/meta/CODELISTS.csv", %w[CODELIST DATATYPE SEQ CODE DECODE SASFMT])
      codelists.each do |cl|
        oid = cl["oid"]
        fmt = format_name(cl)
        Array(cl["items"]).each_with_index do |it, i|
          out[1] << [ oid, cl["data_type"] || "text", i + 1, it["code"], text(it["decode"]), fmt ]
        end
      end
      finish(out)
    end

    # 症例の列の書式（群のコードだけ。その段の群のコードリストの書式）
    def subject_format(name) = (cl = subject_codelist(name)) ? format_name(cl) : nil

    # 群のコードの列（ARMCD・ARMCD2…）の群のコードリスト。ほかの列は nil
    def subject_codelist(name)
      return nil unless (m = /\AARMCD([2-5]?)\z/.match(name))

      stage = m[1].empty? ? 1 : m[1].to_i
      stage == 1 ? arm_codelist : stage_codelists.find { _1["oid"] == EdcSpec::ArmCodelist.oid(stage) }
    end

    # 群のコードリスト（EdcSpec::ArmCodelist と同じ OID・名前。表示は群の列 ARM と同じ文字）。群の列のない出力は nil
    def arm_codelist
      return nil unless @arms

      @arm_codelist ||= { "oid" => EdcSpec::ArmCodelist::OID, "name" => EdcSpec::ArmCodelist::NAME, "data_type" => "text",
                          "items" => @arms.map { { "code" => _1[:code], "decode" => _1[:label] } } }
    end

    # 2 段目からの群のコードリスト CL.ARM2…（その段の群の列があるときだけ。DS-09 決定 23）
    def stage_codelists
      return [] unless @arms && !@fixed_only

      @stage_codelists ||= @later.map do |k|
        { "oid" => EdcSpec::ArmCodelist.oid(k), "name" => EdcSpec::ArmCodelist.name(k), "data_type" => "text",
          "items" => stage_arms(k).map { { "code" => _1[:code], "decode" => _1[:label] } } }
      end
    end

    # その段の群（表示は出力の言語の名前）
    def stage_arms(stage)
      EdcSpec::Randomizations.arm_list(@spec, stage).map { |a| { code: a["code"], label: text(a["name"]) || a["code"] } }
    end

    # export_columns と同じ規則（6.4）: CL. を CL に、数字で終われば F。文字のコードリストは $ を付ける
    def format_name(cl)
      base = cl["oid"].to_s.delete_prefix("CL.")
      name = "CL#{base}#{base.match?(/[0-9]\z/) ? 'F' : ''}"
      cl["data_type"] == "integer" ? name : "$#{name}"
    end

    def text(value)
      return value if value.is_a?(String) && @lang == "ja"
      return Localized.first_text(value, @lang) if value.is_a?(Hash)

      value.is_a?(String) ? value : nil
    end

    def label(ja, en) = Localized.label(ja, en, @lang)
    def flag(v) = truthy(v) ? "Y" : nil
    def date(v) = v.respond_to?(:iso8601) ? v.iso8601 : v.presence

    def number(v)
      return nil if v.nil?

      d = BigDecimal(v.to_s)
      d.frac.zero? ? d.to_i.to_s : d.to_s("F")
    end
  end
end
