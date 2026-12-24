# frozen_string_literal: true

module Exports
  # 記録の出力（DS-12 4.1・6.7・12 章。段階 15 の 15-6。2026-12-16 のユーザーの決定）: 監査証跡・アクセスログ・クエリの履歴・逸脱の一覧・
  # 署名の記録・版の履歴を、CSV（csv/records/。機械のための列もすべて）と表の PDF（pdf/<種類>_<言語>.pdf。A4 横・人が読む列。
  # 条件は表紙）にする。Package が抽出時点のトランザクション（REPEATABLE READ）の中で呼ぶ。行は DB の export_*_rows（依頼の施設・
  # 絞り込み・identifiable の伏せ方は DB が決める）と、版の履歴はビュー release_version_history から読む。
  #
  # - 日時の列は UTC の ISO 8601（…_UTC）と出力者のタイムゾーンの表示（…_LOCAL）の 2 列（README）。
  # - 変更前後の値・条件などの JSON は 1 つの列に JSON の文字で入れる。
  # - CSV は行を DB のカーソルで少しずつ読んで書く（監査証跡・アクセスログは数百万行になる。DS-12 5 章）。PDF は上限までの行をメモリに読む。
  # - PDF は行が多いと作れない（ヘッドレス Chromium の時間の上限）ので PDF_MAX_ROWS までにし、超えたら作り直しても同じなので
  #   失敗にする（TooLarge。Build は試し直さない）。CSV だけなら上限はない
  # - KRI（15-7。DS-12 10 章）も CSV（csv/kri/KRI.csv と KRI_STUDY_MEDIAN.csv）をここで書く。値は画面・MCP と同じ Kri::Stats
  #   （基準日は抽出時点の出力者のタイムゾーンの日付・猶予日数 7 日）。依頼の施設で行を絞り、中央値は試験全体のまま
  #
  #   Records.new(conn:, job:, spec:, dir:, lang:, tz:, encoding:, formats:, requester:).write  # => [files, warnings]
  class Records
    class TooLarge < StandardError; end

    PDF_MAX_ROWS = 5000
    RELEASE_SQL = <<~SQL.squish
      SELECT kind, seq, version_label, created_at, change_reason, created_by_login, draft_seq, package_no, manifest_sha256, requested_by,
             authors::text AS authors, approver_name, approver_login, approved_at, approval_sha256, approval_comment,
             impact_total::text AS impact_total, migrations_done, migrations_total
        FROM release_version_history WHERE study_id = $1 ORDER BY created_at, version_id
    SQL

    def initialize(conn:, job:, spec:, dir:, lang:, tz:, encoding:, formats:, requester:)
      @conn = conn
      @job = job
      @spec = spec || {}
      @dir = dir
      @lang = lang
      @tz = tz
      @encoding = encoding
      @formats = formats
      @requester = requester
      @warnings = []
    end

    # PDF も作るときは、先に行の数を確かめてメモリに読み（上限まで）、CSV も同じ行から書く
    def write
      @listed = listed! if @formats.include?("pdf")
      files = @formats.include?("csv") ? csv_files(@listed || records) : []
      files << pdf if @listed
      [ files, @warnings ]
    end

    private

    def kind = @job["kind"]

    # 1 つの記録（DB の行）から書くファイル: [ファイル名, 列, 記録 → 行の並び]。クエリはやりとりを別のファイルにする
    def sheets
      case kind
      when "audit_trail" then [ [ "AUDIT", AUDIT_COLS, ->(r) { [ audit_csv(r) ] } ] ]
      when "access_log" then [ [ "ACCESS_LOG", ACCESS_COLS, ->(r) { [ access_csv(r) ] } ] ]
      when "queries" then [ [ "QUERIES", QUERY_COLS, ->(r) { [ query_csv(r) ] } ], [ "QUERY_MESSAGES", MESSAGE_COLS, ->(r) { message_csv(r) } ] ]
      when "deviations" then [ [ "DEVIATIONS", DEVIATION_COLS, ->(r) { [ deviation_csv(r) ] } ] ]
      when "signatures" then [ [ "SIGNATURES", SIGNATURE_COLS, ->(r) { [ signature_csv(r) ] } ] ]
      when "release_history" then [ [ "RELEASE_HISTORY", RELEASE_COLS, ->(r) { [ release_csv(r) ] } ] ]
      when "kri" then [ [ "KRI", KRI_COLS, ->(r) { [ kri_csv(r) ] } ] ]
      else raise ArgumentError, "記録の種類 #{kind} はありません"
      end
    end

    # ---- 行（DB）-------------------------------------------------------------------------------------------------
    # [問い合わせ, 値, JSON の列]
    SOURCES = {
      "audit_trail" => [ "SELECT * FROM export_audit_rows($1)", "id", %w[old_value new_value] ],
      "access_log" => [ "SELECT * FROM export_access_log_rows($1)", "id", %w[filters returned] ],
      "queries" => [ "SELECT * FROM export_query_rows($1)", "id", %w[messages] ],
      "deviations" => [ "SELECT * FROM export_deviation_rows($1)", "id", [] ],
      "signatures" => [ "SELECT * FROM export_signature_rows($1)", "id", [] ],
      "release_history" => [ RELEASE_SQL, "study_id", %w[authors impact_total] ]
    }.freeze

    # 記録を 1 件ずつ（少しずつ読む）
    def records
      return kri_rows if kind == "kri"

      sql, key, columns = SOURCES.fetch(kind)
      Db::Cursor.new(@conn, sql, "Exports", [ @job[key] ]).lazy.map { |r| record(r, columns) }
    end

    def record(row, columns)
      out = columns.empty? ? row : row.merge(columns.index_with { json(row[_1]) })
      out = out.merge("masked" => truthy(row["masked"])) if kind == "audit_trail"
      out = out.merge("messages" => out["messages"] || []) if kind == "queries"
      out
    end

    # PDF の行。上限を超えたら、数だけを DB で数えて断る
    def listed!
      list = records.first(PDF_MAX_ROWS + 1)
      return list if list.size <= PDF_MAX_ROWS

      sql, key, = SOURCES.fetch(kind)
      count = @conn.select_value("SELECT count(*) FROM (#{sql}) r", "Exports", [ @job[key] ])
      raise TooLarge, I18n.t("exports.errors.pdf_rows", locale:, count: ActiveSupport::NumberHelper.number_to_delimited(count),
                                                        max: ActiveSupport::NumberHelper.number_to_delimited(PDF_MAX_ROWS))
    end

    def kri = @kri ||= Kri::Stats.new(@job["study_id"].to_i, conn: @conn)

    # 依頼の施設（施設番号。なければ全施設）の行だけ
    def kri_rows
      sites = @job["sites"].is_a?(String) ? JSON.parse(@job["sites"]) : @job["sites"]
      sites ? kri.rows.select { sites.include?(_1["site_code"]) } : kri.rows
    end

    def json(value)
      return value unless value.is_a?(String)

      JSON.parse(value)
    rescue JSON::ParserError
      value
    end

    def truthy(value) = [ true, "t", "true" ].include?(value)

    # ---- CSV --------------------------------------------------------------------------------------------------------
    AUDIT_COLS = %w[SEQ OCCURRED_UTC OCCURRED_LOCAL ACTOR_TZ ACTOR_LOGIN ACTOR_NAME CHANNEL ORIGIN ACTION ACTION_LABEL TARGET_TYPE TARGET_REF
                    SUBJID EVENT_OID FORM_OID ITEM_OID ROW_NO OLD_VALUE NEW_VALUE MASKED REASON REQUEST_ID MCP_PLAN_ID TEST_ROLE].freeze
    ACCESS_COLS = %w[ID OCCURRED_UTC OCCURRED_LOCAL EVENT EVENT_LABEL ACTOR_LOGIN LOGIN_ATTEMPTED CHANNEL TOOL SUBJIDS FILTERS RETURNED REQUEST_ID
                     CLIENT_IP USER_AGENT].freeze
    QUERY_COLS = %w[QUERY_NO SITEID SUBJID EVENT_OID REPEAT_NO FORM_OID GROUP_OID ROW_NO ITEM_OID CHECK_OID ORIGIN STATUS TEXT_JA TEXT_EN
                    RAISED_BY RAISED_UTC RAISED_LOCAL CHANNEL ANSWER_COUNT REOPEN_COUNT CLOSED_BY CLOSED_UTC CLOSED_LOCAL CLOSE_KIND].freeze
    MESSAGE_COLS = %w[QUERY_NO MSG_SEQ KIND CLOSE_KIND BODY AUTHOR CREATED_UTC CREATED_LOCAL CHANNEL].freeze
    DEVIATION_COLS = %w[SITEID SUBJID EVENT_OID REPEAT_NO FORM_OID ROW_NO CHECK_OID MESSAGE_JA MESSAGE_EN QUERY_NO RECORDED_BY RECORDED_UTC
                        RECORDED_LOCAL CURRENT_OUTCOME].freeze
    SIGNATURE_COLS = %w[SITEID SUBJID TARGET_TYPE TARGET_REF MEANING SIGNER_LOGIN SIGNER_NAME SIGNED_UTC SIGNED_LOCAL CONTENT_SHA256
                        INVALIDATED_UTC INVALIDATED_LOCAL INVALIDATED_REASON].freeze
    RELEASE_COLS = %w[KIND SEQ VERSION_LABEL CREATED_UTC CREATED_LOCAL CREATED_BY DRAFT_SEQ CHANGE_REASON PACKAGE_NO MANIFEST_SHA256 REQUESTED_BY
                      AUTHORS APPROVER_LOGIN APPROVER_NAME APPROVED_UTC APPROVED_LOCAL APPROVAL_SHA256 APPROVAL_COMMENT IMPACT_TOTAL
                      MIGRATIONS_DONE MIGRATIONS_TOTAL].freeze

    KRI_COLS = (%w[SITEID SITE_NAME REF_DATE GRACE_DAYS] + Kri::Stats::METRICS.keys.map(&:upcase)).freeze
    KRI_MEDIAN_COLS = (%w[REF_DATE GRACE_DAYS] + Kri::Stats::MEDIAN.map(&:upcase)).freeze

    def folder = kind == "kri" ? "csv/kri" : "csv/records"

    def csv_files(records)
      files = csv(sheets, records)
      files += csv([ [ "KRI_STUDY_MEDIAN", KRI_MEDIAN_COLS, ->(_) { [ kri_median_csv ] } ] ], [ nil ]) if kind == "kri"
      files
    end

    # 記録を 1 回だけ読みながら、sheets のファイルを並べて書く
    def csv(sheets, records)
      FileUtils.mkdir_p(@dir.join(folder))
      outs = sheets.map do |name, header, rows_of|
        path = "#{folder}/#{name}.csv"
        [ path, CsvWriter.new(@dir.join(path), header, encoding: @encoding), rows_of ]
      end
      records.each { |r| outs.each { |_path, w, rows_of| rows_of.call(r).each { w << _1 } } }
      outs.map do |path, w, _rows_of|
        out = w.close
        w.unmappable.each { |column, count| @warnings << { "kind" => "csv_unmappable", "file" => path, "column" => column, "count" => count } }
        { path:, rows: out[:rows], bytes: out[:bytes], sha256: out[:sha256] }
      end
    end

    def audit_csv(r)
      [ r["seq"], utc(r["occurred_at"]), local(r["occurred_at"]), r["tz"], r["actor_login"], r["actor_name"], r["channel"], r["origin"], r["action"],
        I18n.with_locale(locale) { Audit.action_label(r["action"]) }, r["target_type"], r["target_ref"], r["subject_no"], r["event_oid"],
        r["form_oid"], r["item_oid"], r["row_no"], text_json(r["old_value"]), text_json(r["new_value"]), r["masked"] ? "Y" : nil, r["reason"],
        r["request_id"], r["mcp_plan_id"], r["test_role"] ]
    end

    def access_csv(r)
      [ r["id"], utc(r["occurred_at"]), local(r["occurred_at"]), r["event"], label("audit.events.#{r['event']}", r["event"]), r["actor_login"],
        r["login_attempted"], r["channel"], r["tool"], r["subject_nos"], text_json(r["filters"]), text_json(r["returned"]), r["request_id"], r["client_ip"],
        r["user_agent"] ]
    end

    def query_csv(r)
      [ r["number"], r["site_code"], r["subject_no"], r["event_oid"], r["repeat_no"], r["form_oid"], r["group_oid"], r["row_no"], r["item_oid"],
        r["check_oid"], r["origin"], r["status"], r["text_ja"], r["text_en"], r["raised_by"], utc(r["raised_at"]), local(r["raised_at"]),
        r["channel"], r["answer_count"], r["reopen_count"], r["closed_by"], utc(r["closed_at"]), local(r["closed_at"]), r["close_kind"] ]
    end

    def message_csv(r)
      r["messages"].each_with_index.map do |m, i|
        [ r["number"], i + 1, m["kind"], m["close_kind"], m["body"], m["author"], utc(m["created_at"]), local(m["created_at"]), m["channel"] ]
      end
    end

    def deviation_csv(r)
      [ r["site_code"], r["subject_no"], r["event_oid"], r["repeat_no"], r["form_oid"], r["row_no"], r["check_oid"], r["message_ja"],
        r["message_en"], r["query_number"], r["recorded_by"], utc(r["recorded_at"]), local(r["recorded_at"]), r["current_outcome"] ]
    end

    def signature_csv(r)
      [ r["site_code"], r["subject_no"], r["target_type"], r["target_ref"], r["meaning"], r["signer_login"], r["signer_name"], utc(r["signed_at"]),
        local(r["signed_at"]), r["content_sha256"], utc(r["invalidated_at"]), local(r["invalidated_at"]), r["invalidated_reason"] ]
    end

    def release_csv(r)
      [ r["kind"], r["seq"], r["version_label"], utc(r["created_at"]), local(r["created_at"]), r["created_by_login"], r["draft_seq"], r["change_reason"],
        r["package_no"], r["manifest_sha256"], r["requested_by"], text_json(r["authors"]), r["approver_login"], r["approver_name"],
        utc(r["approved_at"]), local(r["approved_at"]), r["approval_sha256"], r["approval_comment"], text_json(r["impact_total"]),
        r["migrations_done"], r["migrations_total"] ]
    end

    def kri_csv(r)
      name = (locale == :en && r["name_en"].presence) || r["name_ja"]
      [ r["site_code"], name, kri.today.iso8601, Kri::Stats::GRACE_DAYS ] + Kri::Stats::METRICS.keys.map { Kri::Stats.text(_1, r[_1]) }
    end

    def kri_median_csv = [ kri.today.iso8601, Kri::Stats::GRACE_DAYS ] + Kri::Stats::MEDIAN.map { Kri::Stats.text(_1, kri.median[_1]) }

    def text_json(value) = value.nil? ? nil : JSON.generate(value)

    def time(value)
      return nil if value.blank?

      value.is_a?(String) ? Time.zone.parse(value) : value
    end

    def utc(value) = time(value)&.utc&.iso8601(6)
    def local(value) = time(value)&.in_time_zone(@tz)&.strftime("%Y-%m-%d %H:%M:%S")
    def locale = @lang.to_s == "en" ? :en : :ja
    def label(key, default) = I18n.t(key, locale:, default: default.to_s)

    # ---- PDF（A4 横・人が読む列。2026-12-16 のユーザーの決定）----------------------------------------------------
    def pdf
      count = @listed.size
      name = "#{kind}_#{locale}.pdf"
      path = "pdf/#{name}"
      FileUtils.mkdir_p(@dir.join("pdf"))
      bytes = Documents::Pdf.render(TablePdf.html(table:, kind:, lang: locale, job: @job, requester: @requester, tz: @tz, count:))
      File.binwrite(@dir.join(path), bytes)
      { path:, rows: count, bytes: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes) }
    end

    # PDF の表: { columns: [見出しのキー], rows: [[セル]], widths: [比] }。セルは文字か { lines: [...] }（改行して並べる）
    def table
      I18n.with_locale(locale) do
        case kind
        when "audit_trail" then audit_table
        when "access_log" then access_table
        when "queries" then query_table
        when "deviations" then deviation_table
        when "signatures" then signature_table
        when "release_history" then release_table
        end
      end
    end

    def who(login, name) = [ name, login ].compact_blank.uniq.join(" / ").presence
    def at(value) = local(value)
    def compact_json(value) = value.nil? ? nil : JSON.generate(value)

    def audit_table
      cols = %w[seq at actor channel action target old_value new_value reason]
      rows = @listed.map do |r|
        place = [ r["subject_no"], r["event_oid"], r["form_oid"], r["item_oid"], r["row_no"] && "##{r['row_no']}" ].compact_blank.join(" / ")
        [ r["seq"].to_s, at(r["occurred_at"]),
          { lines: [ who(r["actor_login"], r["actor_name"]), r["test_role"] && I18n.t("exports.table.test_role", role: r["test_role"]) ].compact },
          [ I18n.t("audit.channels.#{r['channel']}", default: r["channel"].to_s), I18n.t("audit.origins.#{r['origin']}", default: r["origin"].to_s) ].join(" / "),
          Audit.action_label(r["action"]),
          { lines: [ r["target_ref"].presence || r["target_type"], (place if place.present? && place != r["target_ref"]) ].compact },
          r["masked"] ? I18n.t("exports.table.masked") : compact_json(r["old_value"]),
          r["masked"] ? I18n.t("exports.table.masked") : compact_json(r["new_value"]),
          r["reason"] ]
      end
      { columns: cols, rows:, widths: [ 5, 11, 12, 9, 13, 14, 14, 14, 8 ] }
    end

    def access_table
      cols = %w[id at event user channel filters returned client_ip]
      rows = @listed.map do |r|
        [ r["id"].to_s, at(r["occurred_at"]), I18n.t("audit.events.#{r['event']}", default: r["event"].to_s),
          { lines: [ r["actor_login"], r["login_attempted"] && I18n.t("exports.table.login_attempted", login: r["login_attempted"]) ].compact },
          [ I18n.t("audit.channels.#{r['channel']}", default: r["channel"].to_s), r["tool"] ].compact_blank.join(" / "),
          compact_json(r["filters"]), { lines: [ r["subject_nos"], compact_json(r["returned"]) ].compact_blank }, r["client_ip"] ]
      end
      { columns: cols, rows:, widths: [ 5, 11, 11, 11, 10, 22, 22, 8 ] }
    end

    def query_table
      cols = %w[number subject place status text raised closed messages]
      rows = @listed.map do |r|
        text = locale == :en ? (r["text_en"].presence || r["text_ja"]) : (r["text_ja"].presence || r["text_en"])
        [ r["number"], { lines: [ r["site_code"], r["subject_no"] ] },
          { lines: [ [ r["event_oid"], r["repeat_no"] && "(#{r['repeat_no']})" ].compact.join, r["form_oid"],
                     [ r["item_oid"], r["row_no"] && "##{r['row_no']}" ].compact_blank.join(" "), r["check_oid"] ].compact_blank },
          { lines: [ r["status"], r["origin"], I18n.t("exports.table.counts", answers: r["answer_count"].to_i, reopens: r["reopen_count"].to_i) ] },
          text, { lines: [ r["raised_by"], at(r["raised_at"]) ].compact },
          { lines: [ r["closed_by"], at(r["closed_at"]), r["close_kind"] ].compact_blank },
          { lines: r["messages"].map { |m| "#{at(m['created_at'])} #{m['author']}（#{m['kind']}）: #{m['body']}" } } ]
      end
      { columns: cols, rows:, widths: [ 7, 7, 11, 8, 18, 10, 10, 29 ] }
    end

    def deviation_table
      cols = %w[subject place check message query recorded outcome]
      rows = @listed.map do |r|
        message = locale == :en ? (r["message_en"].presence || r["message_ja"]) : (r["message_ja"].presence || r["message_en"])
        [ { lines: [ r["site_code"], r["subject_no"] ] },
          { lines: [ [ r["event_oid"], r["repeat_no"] && "(#{r['repeat_no']})" ].compact.join, r["form_oid"], r["row_no"] && "##{r['row_no']}" ].compact_blank },
          r["check_oid"], message, r["query_number"], { lines: [ r["recorded_by"], at(r["recorded_at"]) ].compact }, r["current_outcome"] ]
      end
      { columns: cols, rows:, widths: [ 9, 13, 12, 30, 9, 14, 8 ] }
    end

    # 署名の意味は、画面と同じ DB の文言をラベルの言語で（§11.50。コードの responsibility などは CSV にだけ出す。2026-12-19 の OQ-SIG-03 で直した）
    def meaning(code) = (@meanings ||= Hash.new { |memo, key| memo[key] = Signatures::Settings.meaning_text(key, locale) })[code]

    # 署名は §11.50 の 3 要素（氏名・日時・意味）を同じ行に並べる（URS-ESG-001）
    def signature_table
      cols = %w[subject target meaning signer signed_at content_sha256 invalidated]
      rows = @listed.map do |r|
        [ { lines: [ r["site_code"], r["subject_no"] ] }, { lines: [ r["target_ref"], r["target_type"] ].compact_blank },
          meaning(r["meaning"]), who(r["signer_login"], r["signer_name"]), at(r["signed_at"]), { hash: r["content_sha256"] },
          { lines: [ at(r["invalidated_at"]), r["invalidated_reason"] ].compact } ]
      end
      { columns: cols, rows:, widths: [ 9, 16, 12, 14, 11, 20, 18 ] }
    end

    def release_table
      cols = %w[version created reason package requested authors approval migrations]
      rows = @listed.map do |r|
        authors = Array(r["authors"]).map { _1.is_a?(Hash) ? (_1["login"] || _1["name"] || _1.values.first) : _1 }.compact.join(", ")
        [ { lines: [ r["version_label"].presence || "#{r['kind']} #{r['seq']}", r["kind"] ] },
          { lines: [ at(r["created_at"]), r["created_by_login"] ].compact }, r["change_reason"],
          { lines: [ r["package_no"], (r["manifest_sha256"] && { hash: r["manifest_sha256"] }) ].compact },
          r["requested_by"], authors.presence,
          { lines: [ r["approver_name"] && who(r["approver_login"], r["approver_name"]), at(r["approved_at"]),
                     (r["approver_name"] && I18n.t("exports.table.approval_meaning")), (r["approval_sha256"] && { hash: r["approval_sha256"] }),
                     r["approval_comment"] ].compact },
          r["migrations_total"].to_i.positive? ? "#{r['migrations_done'].to_i} / #{r['migrations_total'].to_i}" : nil ]
      end
      { columns: cols, rows:, widths: [ 9, 12, 16, 16, 9, 10, 20, 8 ] }
    end
  end
end
