# frozen_string_literal: true

require "erb"
require "fileutils"
require "zip"

module Archives
  # アーカイブの casebooks/（DS-13 決定 3・29・32、7.2）: 症例ごとの PDF を、症例のいる施設ごとの zip（casebooks/<施設>.zip、中は
  # <症例番号>.pdf）にする。2026-12-18 のユーザーの選択（16-3）「フォームごとにまとめる」「症例の監査証跡すべて」「すべて」「日本時間」:
  #
  # - Visit・フォームごとに、値（data/ と同じ行。入力中の値・identifiable の値も）→ そのフォームの変更の履歴 → クエリ（やりとりを含め、
  #   閉じた・取り消したものも）→ フォームへの署名（無効になったものも）を続けて置く
  # - 最後に、症例への署名（緊急キーオープンの署名も）と、フォームに属さない症例の履歴（登録・状態・Visit・割付など）
  # - 変更の履歴は症例に結び付いた監査証跡のすべて。日時はすべて日本時間。言語は日本語だけ（決定 31）
  #
  # 行は作成のトランザクションの中で読んで一時のファイル（Spool）に置き（collect）、PDF はコミットの後に、1 症例ずつ読んで HTML にし、
  # 複数のブラウザで並べて描く（render。Documents::PdfPool）。メモリにあるのは症例の一覧と、描いている数症例の分だけ
  class Casebooks
    include ERB::Util

    SUBJECTS_SQL = "SELECT * FROM archive_data_subject_rows($1)"
    ITEMS_SQL = "SELECT * FROM archive_data_item_rows($1, NULL)"
    AUDIT_SQL = "SELECT * FROM archive_casebook_audit_rows($1)"
    QUERIES_SQL = "SELECT * FROM archive_casebook_query_rows($1)"
    SIGNATURES_SQL = "SELECT * FROM archive_casebook_signature_rows($1)"
    SOURCES = { items: ITEMS_SQL, audits: AUDIT_SQL, queries: QUERIES_SQL, signatures: SIGNATURES_SQL }.freeze
    TZ = "Asia/Tokyo"
    # manifest の casebooks（中身と日時のタイムゾーン）
    CONTENTS = { "contents" => %w[values audit_trail queries signatures], "time_zone" => TZ }.freeze
    SUBJECT_FIELDS = [ %w[status 症例の状態], %w[enrolled_on 登録日], %w[eligibility_confirmed_on 適格性確認日], %w[randomized_on 割付日],
                       %w[treatment_ended_on 治療終了日], %w[ended_on 観察終了日], %w[consent_withdrawn_on 同意撤回日] ].freeze
    QUERY_STATUSES = { "open" => "未回答", "answered" => "回答済み", "closed" => "閉じた", "cancelled" => "取り消し" }.freeze
    QUERY_ORIGINS = { "system" => "システム", "dm" => "DM", "monitor" => "モニター", "ai_draft" => "AI 下書き" }.freeze
    QUERY_KINDS = { "raise" => "発行", "answer" => "回答", "requery" => "再質問", "close" => "クローズ", "cancel" => "取り消し" }.freeze
    CLOSE_KINDS = { "auto" => "自動で閉じた", "data_correct" => "データは正しい", "resolved" => "確認して閉じた" }.freeze
    ORIGINS = { "ai_assisted" => "AI 支援", "system" => "システム" }.freeze
    ITEM_KEYS = %w[value state source version].freeze
    NONE = "<p class=\"none\">ありません。</p>"
    CSS = <<~CSS
      @page { size: A4; margin: 15mm 12mm; @bottom-right { content: counter(page) " / " counter(pages); font-size: 8pt; } }
      body { font-size: 9pt; color: #111; }
      h1 { font-size: 14pt; margin: 0 0 4px; } h2 { font-size: 11pt; margin: 14px 0 4px; border-bottom: 1px solid #1f3a5f; }
      h3 { font-size: 10pt; margin: 10px 0 2px; } h4 { font-size: 9pt; margin: 6px 0 2px; color: #1f3a5f; }
      .note { color: #555; font-size: 8pt; margin: 0 0 8px; } .none { color: #555; margin: 2px 0 6px; } .query { margin: 4px 0 2px; }
      table { border-collapse: collapse; width: 100%; margin: 2px 0 6px; }
      th, td { border: 1px solid #999; padding: 2px 4px; text-align: left; vertical-align: top; overflow-wrap: anywhere; }
      th { background: #eef2f7; width: 32%; font-weight: normal; } .removed { color: #888; text-decoration: line-through; }
      table.log { font-size: 8pt; table-layout: fixed; } table.log th { width: auto; } .void { color: #888; } small { color: #555; }
    CSS

    attr_reader :sites

    def initialize(archive:, study_oid:, study_name:, snapshot:, sites:, spool:)
      @archive = archive
      @study_oid = study_oid
      @study_name = study_name
      @snapshot = snapshot
      @sites = Array(sites)
      @spool = spool
    end

    # 作成のトランザクションの中で: 症例・値・変更の履歴・クエリ・署名と、版の spec（ラベル・Visit とフォームの順）
    def collect(conn, spec)
      @subjects = conn.select_all(SUBJECTS_SQL, "Archives", [ @archive["id"] ]).to_a
      SOURCES.each { |kind, sql| @spool.write(kind, Db::Cursor.new(conn, sql, "Archives", [ @archive["id"] ])) }
      @forms = Array(spec["forms"]).to_h { [ _1["oid"], _1 ] }
      @events = Array(spec["events"]).each_with_index.to_h { |e, i| [ e["oid"], e.merge("index" => i) ] }
      self
    end

    # 施設ごとの zip。=> 作ったファイルの名前（dir の中）
    def render(dir)
      dir = Pathname(dir)
      FileUtils.mkdir_p(dir)
      by_site = @subjects.group_by { _1["site_code"] }
      Documents::PdfPool.open(workers: Settings.pdf_workers) do |pool|
        @sites.map { |site| "#{site}.zip".tap { write_zip(pool, dir.join(_1), by_site.fetch(site, [])) } }
      end
    end

    # 1 症例の PDF の HTML（テストが中身を確かめる）
    def html_for(site_code, subject_no)
      html(@subjects.find { _1.values_at("site_code", "subject_no") == [ site_code, subject_no ] } || raise(KeyError, subject_no))
    end

    private

    # PDF は複数のブラウザで並べて描くが、症例の順に渡される
    def write_zip(pool, path, subjects)
      names = subjects.each
      Zip::OutputStream.open(path.to_s) do |zos|
        pool.render_each(subjects.lazy.map { html(_1) }) do |pdf|
          zos.put_next_entry("#{safe(names.next['subject_no'])}.pdf")
          zos.write(pdf)
        end
      end
    end

    def html(subject)
      key = subject.values_at("site_code", "subject_no")
      @rows = SOURCES.keys.index_with { @spool.read(_1, key) }
      <<~HTML
        <!DOCTYPE html><html lang="ja"><head><meta charset="utf-8"><title>#{h(subject['subject_no'])}</title><style>#{CSS}</style></head><body>
        <h1>症例 #{h(subject['subject_no'])}（施設 #{h(subject['site_code'])}）</h1>
        <p class="note">#{h(@study_oid)} #{h(@study_name)} ／ アーカイブ #{h(@archive['number'])} ／ 抽出時点 #{h(jst(@snapshot))}<br>
        日時はすべて日本時間（#{TZ}）です。入力中のフォームの値と identifiable の値も入れています。変更の履歴はこの症例の監査証跡のすべてで、
        フォームの操作はフォームの欄に、ほかの操作は最後の「症例の履歴」に置いています。</p>
        <table>#{SUBJECT_FIELDS.map { |k, label| "<tr><th>#{label}</th><td>#{h(subject[k])}</td></tr>" }.join}</table>
        #{visits}
        <h2>症例への署名</h2>
        #{signatures(@rows[:signatures].reject { _1['form_oid'] })}
        <h2>症例の履歴（フォームに属さない操作）</h2>
        #{history(@rows[:audits].reject { _1['form_oid'] }, visit: true)}
        </body></html>
      HTML
    end

    # Visit・回・フォームの順（spec の Visit の順と Visit の中のフォームの順。spec にないものは後ろ）に、値・変更の履歴・クエリ・署名を置く
    def visits
      keys = @rows.values.flat_map { |rows| rows.filter_map { form_key(_1) } }.uniq.sort_by { order(_1) }
      return "<p class=\"none\">フォームはありません。</p>" if keys.empty?

      keys.chunk_while { |a, b| a[0, 2] == b[0, 2] }.map do |forms|
        "<h2>#{h(visit_name(*forms.first[0, 2]))}</h2>#{forms.map { form(_1) }.join}"
      end.join
    end

    def form(key)
      pick = ->(kind) { @rows[kind].select { form_key(_1) == key } }
      f = @forms[key[2]]
      items = pick.(:items)
      title = [ key[2], items.map { _1["form_status"] }.uniq.compact.join("・").presence ].compact.join("・")
      "<h3>#{h(label(f&.dig('name'), key[2]))}（#{h(title)}）</h3>#{values(f, items)}" \
        "<h4>変更の履歴</h4>#{history(pick.(:audits))}<h4>クエリ</h4>#{queries(f, pick.(:queries))}" \
        "<h4>署名</h4>#{signatures(pick.(:signatures))}"
    end

    def values(form, rows)
      return "<p class=\"none\">入力した値はありません。</p>" if rows.empty?

      body = rows.map do |r|
        value = r["value"].presence || (r["state"].present? && r["state"] != "value" ? "（#{r['state']}）" : "")
        "<tr#{' class="removed"' if r['row_removed'] == true}><th>#{h(item_name(form, r['item_oid'], r['row_no']))}<br>" \
          "<small>#{h(r['item_oid'])}</small></th><td>#{h(value)}</td></tr>"
      end
      "<table>#{body.join}</table>"
    end

    # 変更の履歴（監査証跡の行）。visit: true なら項目の代わりに Visit の列（フォームに属さない操作）
    def history(rows, visit: false)
      return NONE if rows.empty?

      head = [ "番号", "日時", "操作者", "操作", (visit ? "Visit" : "項目"), "変更前", "変更後", "理由" ]
      body = rows.map do |r|
        where = visit ? r["event_oid"] && visit_name(r["event_oid"], r["repeat_no"]) : item_name(@forms[r["form_oid"]], r["item_oid"], r["row_no"])
        cells = [ r["seq"], jst(r["occurred_at"]), [ who(r["actor_login"], r["actor_name"]), r["test_role"] && "テスト用の役 #{r['test_role']}" ],
                  [ Audit.action_labels[r["action"]] || r["action"], r["action"], ORIGINS[r["origin"]], ("MCP" if r["channel"] == "mcp") ],
                  [ where, r["target_ref"] ], change(r["old_value"]), change(r["new_value"]), r["reason"] ]
        "<tr>#{cells.map { "<td>#{lines(_1)}</td>" }.join}</tr>"
      end
      table(head, body, [ 5, 10, 13, 14, 13, 14, 20, 11 ])
    end

    def queries(form, rows)
      return NONE if rows.empty?

      rows.map do |q|
        status = [ QUERY_STATUSES[q["status"]] || q["status"], CLOSE_KINDS[q["close_kind"]] ].compact.join("・")
        title = [ q["number"], item_name(form, q["item_oid"], q["row_no"]), QUERY_ORIGINS[q["origin"]] || q["origin"], status, q["check_oid"] ]
        body = [ [ jst(q["raised_at"]), q["raised_by"], "発行", q["text_ja"].presence || q["text_en"] ] ]
        body += Array(json(q["messages"])).map do |m|
          [ jst(m["created_at"]), m["author"], [ QUERY_KINDS[m["kind"]] || m["kind"], CLOSE_KINDS[m["close_kind"]] ].compact.join("・"), m["body"] ]
        end
        "<p class=\"query\"><b>#{title.compact_blank.map { h(_1) }.join(' ／ ')}</b></p>" \
          "#{table(%w[日時 書いた人 種類 本文], body.map { |cells| "<tr>#{cells.map { "<td>#{lines(_1)}</td>" }.join}</tr>" }, [ 14, 16, 16, 54 ])}"
      end.join
    end

    # 署名の意味は、画面と同じ DB の文言（§11.50。症例 PDF は日本語。2026-12-19 の OQ-SIG-03 で、独自の短い言い方から直した）
    def meaning(code) = (@meanings ||= Hash.new { |memo, key| memo[key] = Signatures::Settings.meaning_text(key, :ja) })[code]

    def signatures(rows)
      return NONE if rows.empty?

      body = rows.map do |g|
        void = g["invalidated_at"] && [ "無効 #{jst(g['invalidated_at'])}", g["invalidated_reason"] ]
        cells = [ jst(g["signed_at"]), who(g["signer_login"], g["signer_name"]), [ meaning(g["meaning"]), g["target_ref"] ],
                  g["content_sha256"], void ]
        "<tr#{' class="void"' if void}>#{cells.map { "<td>#{lines(_1)}</td>" }.join}</tr>"
      end
      table([ "日時", "署名者", "意味・対象", "内容の SHA-256", "無効" ], body, [ 12, 17, 17, 32, 22 ])
    end

    # 列の幅は % で決める（長い JSON・SHA-256 で日時の列が潰れないように）
    def table(head, body, widths)
      cols = widths.map { "<col style=\"width: #{_1}%\">" }.join
      "<table class=\"log\"><colgroup>#{cols}</colgroup><tr>#{head.map { "<th>#{h(_1)}</th>" }.join}</tr>#{body.join}</table>"
    end
    def lines(value) = Array(value).map(&:to_s).compact_blank.uniq.map { h(_1) }.join("<br>")

    def form_key(row) = row["form_oid"] && [ row["event_oid"], row["repeat_no"].to_i, row["form_oid"] ]

    def order(key)
      event = @events[key[0]]
      [ event ? event["index"] : @events.size, key[0].to_s, key[1], Array(event&.dig("forms")).index(key[2]) || Float::INFINITY, key[2] ]
    end

    def visit_name(event_oid, repeat_no)
      repeat = repeat_no.to_i > 1 ? "（#{repeat_no} 回目）" : ""
      "#{label(@events[event_oid]&.dig('name'), event_oid)}#{repeat}"
    end

    # 項目の表示の名前。繰り返しのグループ・2 行目からは行の番号を前に。項目のない行の操作（行の入力完了など）は行の番号だけ
    def item_name(form, item_oid, row_no)
      groups = Array(form&.dig("item_groups"))
      row = row_no && (row_no.to_i > 1 || groups.any? { _1["repeating"] }) ? "［#{row_no}］" : ""
      return (row.presence && "行 #{row_no}") unless item_oid

      item = groups.flat_map { Array(_1["items"]) }.find { _1["oid"] == item_oid }
      "#{row}#{label(item&.dig('label'), item_oid)}"
    end

    # 監査証跡の変更前後: 値の記録は値だけ（未実施・値なしは言葉で）、ほかは JSON のまま
    def change(value)
      v = json(value)
      return nil if v.nil?
      return JSON.generate(v) unless v.is_a?(Hash) && v.key?("value") && (v.keys - ITEM_KEYS).empty?
      return "（未実施）" if v["state"] == "not_done"

      v["value"].nil? ? "（値なし）" : v["value"].to_s
    end

    def who(login, name) = [ name, login && "（#{login}）" ].compact_blank.join
    def json(value) = value.is_a?(String) ? JSON.parse(value) : value

    def jst(value)
      return nil if value.blank?

      (value.is_a?(String) ? Time.zone.parse(value) : value).in_time_zone(TZ).strftime("%Y-%m-%d %H:%M:%S")
    end

    def label(value, fallback) = DataCapture::Presenter.text(value, "ja").presence || fallback.to_s
    def safe(name) = name.to_s.gsub(/[^A-Za-z0-9_.-]/, "_")
  end
end
