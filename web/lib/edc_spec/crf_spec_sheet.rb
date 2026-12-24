# frozen_string_literal: true

require "caxlsx"
require_relative "ecdsl"
require_relative "util"
require_relative "arm_codelist"

module EdcSpec
  # CRF 仕様書（Excel。URS-PRT-004、DS-03 決定 11）。Python の spec/tools/spec_to_xlsx.py の build の Ruby 版。
  # シート・列・文言・色は Python 版と同じにし、spec/tests/test_crf_output_diff.py で値と AI の行の色の一致を確かめる。
  #
  #   EdcSpec::CrfSpecSheet.new(spec, report:, generated_at: Time.current).to_xlsx      # => xlsx のバイト列
  #   report: { errors: [{ "where" =>, "msg" => }, ...], warnings: [...] }（EdcSpec::Lint の結果）
  #
  # シート: 表紙 / SoA / イベント / フォーム一覧 / 項目定義 / コードリスト / エディットチェック / 割付設計 / 検証結果。
  # 各シートにレビュー欄（結果・コメント）を設け、AI 生成（origin: ai）の行を黄にする。
  # Python 版と違うところ（Ruby 版だけ。省けば Python 版と同じ）: review:（要素のキー → EDC の AI の変更のレビューの状態
  # approved / rejected / unreviewed）を渡すと、表紙に EDC の版とレビューの件数を足し、要素のシートの「レビュー結果」の列に、EDC で
  # レビュー済みの要素は OK、差し戻しの要素は 要修正 を入れる（未レビューは空欄。列は足さない。2026-12-13 のユーザーの選択）。
  # sdtm: false で、項目定義の「SDTM 注釈」とコードリストの「提出値」の列を外す（EDC の出力。2026-12-13 のユーザーの選択で、SDTM は
  # 別のシステムで扱う）。既定（true）は Python 版と同じ列。抽出メモ（--extraction）の転記は EDC にはない。
  # history:（EDC の版の記録の行）を渡すと、表紙の次に「改訂履歴」のシートを足す。pdf: true は提出用の PDF の元（レビュー欄・
  # AI の行の色・入力規則・フィルター・凡例・検証結果のシートを出さない。仕様だけ。2026-12-13 のユーザーの選択）。
  # 表紙（ロゴ・表題・文書の情報・署名欄（作成・承認）・凡例・シートの一覧）とページ設定（A4。表紙は縦で 1 ページ、ほかは横で幅を 1 ページ、
  # 項目定義・エディットチェックは横 2 ページで左の列を繰り返す。下の欄に試験・ページ番号・シート名）は Python 版と同じ。
  class CrfSpecSheet
    include Util

    # caxlsx の pageSetup に pageOrder（ページの順）がないため足す（幅の広いシートで、同じ行の続きを次のページにする）
    module PageOrder
      attr_accessor :page_order

      def to_xml_string(str = +"")
        return super unless page_order

        str << super(+"").sub("<pageSetup ", %(<pageSetup pageOrder="#{page_order}" ))
      end
    end
    Axlsx::PageSetup.prepend(PageOrder)

    FONT = "Meiryo UI"
    HEAD_FILL = "D9D9D9"
    AI_FILL = "FFF2CC"
    REVIEW_FILL = "E2EFDA"
    REVIEW_COLS = %w[レビュー結果 レビューコメント].freeze
    EDC_REVIEW = "EDC のレビュー"
    REVIEW_RESULTS = { "approved" => "OK", "rejected" => "要修正" }.freeze # EDC のレビューの状態 → レビュー結果の選択肢
    NAVY = "16325B" # 画面のネイビー（web/app/javascript/theme.ts）
    KEY_FILL = "E8EDF4"
    LOGO = File.expand_path("../../public/brand/daybraik-logo-print.png", __dir__) # 表紙の左上のロゴ（なければ出さない）
    COVER_WIDTHS = [ 20, 30, 20, 24 ].freeze
    SHEET_NOTES = {
      "改訂履歴" => "EDC の版の記録（版・種類・日時・作成者・経路・基にした版・変えた要素の数・変更理由）",
      "SoA" => "Visit × フォーム表",
      "イベント" => "Visit の定義（ウィンドウ・繰り返し・使うフォーム）",
      "フォーム一覧" => "フォームの一覧（ドメイン・項目数・使う Visit・記入上の注意・SDV）",
      "項目定義" => "項目の定義（データ型・桁数・コードリスト・必須・表示条件・自動計算・CDASH）",
      "コードリスト" => "選択肢（コード・表示）",
      "エディットチェック" => "エディットチェック（判定式・クエリ文・テストケース）",
      "割付設計" => "割付の方法・群・因子",
      "検証結果" => "spec の検査の結果（エラー・警告）"
    }.freeze
    LEGEND_REVIEW = "OK / 要修正 / 削除 / 質問 から選ぶ（削除: 収集しない要素。行は消さずに印を付ける。本番の後は削除でなく使用終了になる）"
    WIDE_SHEETS = { "項目定義" => "A:E", "エディットチェック" => "A:B" }.freeze # 横 2 ページに分け、左の列を繰り返す
    HISTORY_HEADERS = %w[版 種類 作成日時 作成者 経路 基にした版 プロトコル スペック版 変えた要素 変更理由].freeze
    METHODS = { "permuted_block" => "置換ブロック法", "stratified_block" => "層別ブロック法", "minimization" => "最小化法",
                "list" => "割付表方式" }.freeze

    def initialize(spec, report:, generated_at: Time.now, review: nil, version_label: nil, review_counts: nil, sdtm: true, history: nil,
                   pdf: false)
      @spec = spec
      @errors = report.fetch(:errors)
      @warnings = report.fetch(:warnings)
      @generated_at = generated_at
      @review = review
      @version_label = version_label
      @review_counts = review_counts
      @sdtm = sdtm
      @history = history
      @pdf = pdf
      @review = nil if pdf # 提出用はレビュー欄を出さない
    end

    def to_xlsx
      package = Axlsx::Package.new
      package.use_shared_strings = true
      @book = package.workbook
      styles!
      build
      package.to_stream.read
    end

    private

    def py(v) = Ecdsl.py_str(v)

    def ja(v)
      return "" if v.nil?
      return v if v.is_a?(String)

      [ v["ja"] ].find { t?(_1) } || ""
    end

    def en(v) = v.is_a?(Hash) ? v.fetch("en", "") : ""

    def src(s)
      return "" unless t?(s)

      doc = s.fetch("document", "protocol")
      ver = t?(s["version"]) ? " v#{py(s['version'])}" : ""
      "#{py(doc)}#{ver} §#{py(s['section'])}" + (t?(s["note"]) ? " (#{py(s['note'])})" : "")
    end

    # 使用終了の注記（specio.retired_note と同じ。日本語）
    def retired_note(ret, reason: true)
      return "" unless t?(ret)

      parts = []
      parts << "プロトコル v#{py(ret['protocol_version'])} 以降" if t?(ret["protocol_version"])
      parts << "後継: #{py(ret['replaced_by'])}" if ret.key?("replaced_by")
      parts << ja(ret["reason"]) if reason
      parts.empty? ? "使用終了" : "使用終了（#{parts.join(' / ')}）"
    end

    # データ型の欄（Python の dtype_text と同じ）。partial_date は不明を許す範囲を添える（allow_unknown。省略時は日だけ）
    def dtype_text(it)
      return it["data_type"] unless it["data_type"] == "partial_date"

      it["allow_unknown"] == "month_day" ? "partial_date（月日の不明可）" : "partial_date（日の不明可）"
    end

    def sdtm_text(it)
      return "[NOT SUBMITTED]" if t?(it["not_submitted"])

      out = []
      (it["sdtm"] || []).each do |a|
        out << if a["domain"].start_with?("SUPP")
          "#{a['qnam']} in #{a['domain']}"
        else
          "#{a['domain']}.#{a['variable']}" + (t?(a["when"]) ? " when #{a['when']}" : "")
        end
        (a["fixed"] || {}).each { |k, v| out << "#{a['domain']}.#{py(k)} = #{py(v)}" }
      end
      out.join("\n")
    end

    # Python の json.dumps(v, ensure_ascii=False) と同じ文字列
    def py_json(v)
      case v
      when Hash then "{" + v.map { |k, x| "#{JSON.generate(key_string(k))}: #{py_json(x)}" }.join(", ") + "}"
      when Array then "[" + v.map { py_json(_1) }.join(", ") + "]"
      when nil then "null"
      when true, false then v.to_s
      when Float then Ecdsl.py_float_repr(v).then { %w[nan inf -inf].include?(_1) ? { "nan" => "NaN", "inf" => "Infinity", "-inf" => "-Infinity" }[_1] : _1 }
      when Integer then v.to_s
      else JSON.generate(v.to_s)
      end
    end

    # ---------------------------------------------------------------- 書式
    def styles!
      st = @book.styles
      border = { style: :thin, color: "FF999999", edges: %i[left right top bottom] }
      base = { font_name: FONT, sz: 9, border: }
      head = base.merge(b: true, alignment: { horizontal: :center, vertical: :center, wrap_text: true })
      cell = base.merge(alignment: { vertical: :top, wrap_text: true })
      cover = { font_name: FONT, sz: 10, alignment: { vertical: :center, wrap_text: true }, border: }
      @s = {
        head: st.add_style(head.merge(bg_color: HEAD_FILL)),
        review_head: st.add_style(head.merge(bg_color: REVIEW_FILL)),
        cell: st.add_style(cell),
        ai: st.add_style(cell.merge(bg_color: AI_FILL)),
        center: st.add_style(base.merge(alignment: { horizontal: :center, vertical: :center })),
        cover_title: st.add_style(font_name: FONT, sz: 22, b: true, fg_color: NAVY),
        cover_study: st.add_style(font_name: FONT, sz: 13, b: true, fg_color: NAVY, alignment: { vertical: :center, wrap_text: true }),
        cover_sub: st.add_style(font_name: FONT, sz: 9, fg_color: "666666"),
        band: st.add_style(bg_color: NAVY),
        section: st.add_style(font_name: FONT, sz: 11, b: true, fg_color: NAVY, border: { style: :medium, color: "FF#{NAVY}", edges: [ :bottom ] }),
        cover_key: st.add_style(cover.merge(b: true, bg_color: KEY_FILL)),
        cover_ai: st.add_style(cover.merge(b: true, bg_color: AI_FILL)),
        cover_val: st.add_style(cover),
        sig_head: st.add_style(cover.merge(b: true, bg_color: KEY_FILL, alignment: { horizontal: :center, vertical: :center })),
        sig_role: st.add_style(cover.merge(b: true, alignment: { vertical: :center })),
        sig_cell: st.add_style(cover.merge(alignment: { vertical: :center }))
      }
    end

    def types(values)
      values.map do |v|
        case v
        when String then :string
        when Integer then :integer
        when Float then :float
        when true, false then :boolean
        end
      end
    end

    def col(n) = Axlsx.col_ref(n - 1)

    # 表のシート（Python の table_sheet と同じ: 見出しの行・枠・折り返し・列幅・AI の行の色・レビュー欄の選択肢・固定・フィルター）
    # edc: true のシートは、行の最後の値（edc_cell が足す）を「レビュー結果」に入れる（review: を渡したときだけ）
    def table_sheet(title, headers, rows, widths, review: true, ai_col: nil, center_from: nil, edc: false)
      review &&= !@pdf # 提出用（pdf: true）はレビュー欄・AI の行の色・入力規則・フィルターを出さない
      ai_col = nil if @pdf
      hdr = headers + (review ? REVIEW_COLS : [])
      @book.add_worksheet(name: title) do |ws|
        ws.add_row(hdr, style: hdr.each_index.map { review && _1 >= headers.size ? @s[:review_head] : @s[:head] }, types: :string)
        rows.each do |r|
          result = ""
          r, result = [ r[0...-1], r.last ] if edc && @review
          vals = r + (review ? [ result, "" ] : [])
          ai = !ai_col.nil? && r[ai_col] == "ai"
          style = vals.each_index.map do |i|
            if center_from && i >= center_from then @s[:center]
            elsif ai && i < headers.size then @s[:ai]
            else @s[:cell]
            end
          end
          ws.add_row(vals, style:, types: types(vals))
        end
        all = widths + [ 12, 30 ]
        ws.column_widths(*hdr.each_index.map { _1 < widths.size + 2 ? all[_1] : 12 })
        last = ws.rows.size
        if review && last > 1
          c = col(headers.size + 1)
          ws.add_data_validation("#{c}2:#{c}#{last}", type: :list, formula1: '"OK,要修正,削除,質問"', allowBlank: true, hideDropDown: false)
        end
        freeze(ws, headers.size > 3)
        ws.auto_filter.range = "A1:#{col(hdr.size)}#{last}" unless @pdf
      end
    end

    def freeze(ws, with_first_column)
      ws.sheet_view.pane do |pane|
        pane.state = :frozen
        pane.y_split = 1
        pane.x_split = 1 if with_first_column
        pane.top_left_cell = with_first_column ? "B2" : "A2"
        pane.active_pane = with_first_column ? :bottom_right : :bottom_left
      end
    end

    # EDC のレビューの結果（review: を渡したときだけ、行の最後に足す。table_sheet(edc: true) が「レビュー結果」に移す）
    def edc_cell(row, key) = @review ? row + [ REVIEW_RESULTS.fetch(@review[key], "") ] : row

    # SDTM の列を外す（sdtm: false のとき）。見出し・行・列幅から同じ位置を除く
    def without_sdtm(name, headers, rows, widths)
      i = headers.index(name)
      return [ headers, rows, widths ] if @sdtm || i.nil?

      drop = ->(a) { a.reject.with_index { |_, k| k == i } }
      [ drop.(headers), rows.map { drop.(_1) }, drop.(widths) ]
    end

    # ---------------------------------------------------------------- シート
    def build
      st = @spec["study"]
      evs = @spec["events"]
      history_sheet if @history
      soa_sheet(evs)
      events_sheet(evs)
      forms_sheet(evs)
      items_sheet
      codelists_sheet
      checks_sheet
      randomization_sheet
      unless @pdf
        lint_rows = (@errors.map { [ "ERROR", _1 ] } + @warnings.map { [ "WARN", _1 ] }).map { |lv, e| [ lv, "#{e['where']}: #{e['msg']}" ] }
        table_sheet("検証結果", %w[区分 内容], lint_rows.empty? ? [ [ "OK", "エラー・警告なし" ] ] : lint_rows, [ 8, 110 ], review: false)
      end
      cover_sheet(st) # 表紙はシートの一覧を書くため最後に作り、先頭に入れる
      page_setup!
    end

    # 改訂履歴（EDC の版の記録。出す版までのすべての版。2026-12-13 のユーザーの選択）
    def history_sheet
      rows = @history.map { |h| HISTORY_HEADERS.map { h.fetch(_1, "") } }
      table_sheet("改訂履歴", HISTORY_HEADERS, rows, [ 7, 9, 22, 28, 8, 10, 14, 9, 9, 56 ], review: false)
    end

    # 表示の幅（全角は 2。Python の east_asian_width の W・F・A に近い）。表紙の結合した欄の行の高さを決める
    def text_width(v)
      v.to_s.each_char.sum { _1.match?(/[\p{Han}\p{Hiragana}\p{Katakana}\u3000-\u303F\uFF01-\uFF60\uFFE0-\uFFE6\u2010-\u27BF]/) ? 2 : 1 }
    end

    def lines(v, per) = [ 1, (text_width(v) + per - 1) / per ].max

    # ページ設定（Python の page_setup と同じ）
    def page_setup!
      f = %(&"#{FONT},Regular"&8)
      footer = "&L#{f}#{"#{@spec['study']['oid']}  CRF 仕様書  スペック版 #{py(@spec['spec_version'])}".gsub('&', '&&')}&C#{f}&P / &N&R#{f}&A"
      @book.worksheets.each_with_index do |ws, i|
        cover = ws.name == "表紙"
        wide = WIDE_SHEETS[ws.name]
        ws.page_setup.set(paper_size: 9, orientation: cover ? :portrait : :landscape, fit_to_width: wide ? 2 : 1, fit_to_height: cover ? 1 : 0)
        ws.page_setup.page_order = "overThenDown" if wide
        ws.page_margins.set(left: 0.4, right: 0.4, top: 0.5, bottom: 0.6, header: 0.3, footer: 0.3)
        ws.header_footer.set(odd_footer: footer)
        if cover
          ws.print_options.horizontal_centered = true
        else
          titles = [ ("'#{ws.name}'!$#{wide.sub(':', ':$')}" if wide), "'#{ws.name}'!$1:$1" ].compact.join(",")
          @book.add_defined_name(titles, local_sheet_id: i, name: "_xlnm.Print_Titles")
        end
      end
    end

    def sig_summary(st)
      sg = st["signatures"] || {}
      return "使わない" unless t?(sg.fetch("enabled", st["regulatory_category"] == "gcp"))
      return "フォームごと（" + (sg["forms"] || []).join("、") + "）" if sg.fetch("level", "subject") == "form"

      "症例ごと（全フォームの入力完了後）"
    end

    def sdv_summary(st)
      sd = st["sdv"] || {}
      return "使わない" unless t?(sd.fetch("enabled", st["regulatory_category"] == "gcp"))

      n = sd.fetch("full_first_subjects", 0)
      "フォーム・項目の「SDV」列が ○ の項目" + (t?(n) ? "。各施設の最初の #{py(n)} 例は全項目" : "")
    end

    def cover_sheet(st)
      p = st["protocol"]
      rows = [
        [ "試験", ja(st["name"]) ],
        [ "Study OID", st["oid"] ],
        [ "プロトコル", "#{py(p['number'])} v#{py(p['version'])}" + (t?(p["date"]) ? " (#{py(p['date'])})" : "") ],
        [ "規制区分 / 盲検性", "#{py(st['regulatory_category'])} / #{py(st['blinding'])}" ],
        [ "スペック版", @spec["spec_version"] ]
      ]
      rows << [ "EDC の版", @version_label ] if (@review || @history) && @version_label
      rows += [
        [ "出力日時", @generated_at.strftime("%Y-%m-%d %H:%M") ],
        [ "責任医師の署名", sig_summary(st) ],
        [ "SDV", sdv_summary(st) ]
      ]
      rows << [ "検証結果", "エラー #{@errors.size} 件 / 警告 #{@warnings.size} 件（「検証結果」シート参照）" ] unless @pdf
      if @review
        c = @review_counts || {}
        rows << [ EDC_REVIEW, "AI が変えた要素 #{@review.size} 件（未レビュー #{c.fetch(:unreviewed, 0)} 件・差し戻し #{c.fetch(:rejected, 0)} 件）。" \
                              "各シートの「レビュー結果」列に、EDC でレビュー済みの要素は OK、差し戻しの要素は 要修正 を入れた（未レビューは空欄）" ]
      end
      sheets = @book.worksheets.map(&:name)
      @book.insert_worksheet(0, name: "表紙") do |ws|
        logo(ws)
        ws.add_row([], height: 40)
        ws.add_row([], height: 6)
        ws.add_row([ "CRF 仕様書", nil, nil, nil ], style: [ @s[:cover_title] ] * 4, height: 34, types: :string)
        ws.add_row([ rows[0][1], nil, nil, nil ], style: [ @s[:cover_study] ] * 4, height: 22 * lines(rows[0][1], 90), types: :string)
        ws.add_row([ "試験スペック（spec YAML）から自動生成", nil, nil, nil ], style: [ @s[:cover_sub] ] * 4, types: :string)
        %w[A3:D3 A4:D4 A5:D5].each { ws.merge_cells(_1) }
        ws.add_row([ nil ] * 4, style: [ @s[:band] ] * 4, height: 4)
        ws.add_row([])
        section = ->(title) { ws.add_row([ title, nil, nil, nil ], style: [ @s[:section] ] * 4, height: 20, types: :string) }
        pair = lambda do |k, v, key = @s[:cover_key]|
          ws.add_row([ k, v, nil, nil ], style: [ key, @s[:cover_val], @s[:cover_val], @s[:cover_val] ], height: 17 * lines(v, 72),
                                         types: types([ k, v ]) + [ :string, :string ])
          ws.merge_cells("B#{ws.rows.size}:D#{ws.rows.size}")
        end
        section.("文書の情報")
        rows.each { |k, v| pair.(k, v) }
        ws.add_row([])
        section.("作成・承認") # レビュー者の署名欄は置かない（2026-12-13 のユーザーの指示）
        ws.add_row(%w[役割 氏名 日付 署名], style: [ @s[:sig_head] ] * 4, types: :string)
        [ "作成（DM）", "承認" ].each do |role|
          ws.add_row([ role, "", "", "" ], style: [ @s[:sig_role] ] + [ @s[:sig_cell] ] * 3, height: 30, types: :string)
        end
        unless @pdf
          ws.add_row([])
          section.("凡例")
          pair.("黄色の行", "AI が生成した要素（origin: ai）", @s[:cover_ai])
          pair.("レビュー結果", LEGEND_REVIEW)
        end
        ws.add_row([])
        section.("シートの一覧")
        sheets.each { pair.(_1, SHEET_NOTES.fetch(_1, "")) }
        ws.column_widths(*COVER_WIDTHS)
      end
    end

    def logo(ws)
      return unless File.exist?(LOGO)

      w, h = File.binread(LOGO, 24).byteslice(16, 8).unpack("NN") # PNG の IHDR
      ws.add_image(image_src: LOGO, noSelect: true, noMove: true) do |img|
        img.height = 46
        img.width = (46.0 * w / h).round
        img.start_at 0, 0
      end
    end

    def mark(e, fo)
      ref = event_form_refs(e).to_h
      return "" unless ref.key?(fo)

      t?(ref[fo]) ? "●（使用終了）" : "●"
    end

    def soa_sheet(evs)
      rows = @spec["forms"].map { |f| [ f["oid"], ja(f["name"]) ] + evs.map { mark(_1, f["oid"]) } }
      table_sheet("SoA", [ "Form", "フォーム名" ] + evs.map { "#{_1['oid']}\n#{ja(_1['name'])}" }, rows, [ 10, 28 ] + [ 12 ] * evs.size,
                  review: false, center_from: 2)
    end

    def window_text(win)
      return "" unless t?(win)

      "#{py(win['anchor'])} Day #{py(win['target_day'])} (-#{py(win.fetch('minus', 0))}/+#{py(win.fetch('plus', 0))})" +
        (t?(win["interval_days"]) ? "、以降 #{py(win['interval_days'])} 日ごと" : "")
    end

    def events_sheet(evs)
      rows = evs.map do |e|
        forms = event_form_refs(e).map { |fo, ret| fo + (t?(ret) ? "（#{retired_note(ret, reason: false)}）" : "") }.join(", ")
        edc_cell([ e["oid"], ja(e["name"]), en(e["name"]), e["type"], e.fetch("visitnum", ""), window_text(e["window"]),
                   t?(e["repeating"]) ? "はい" : "", forms, src(e["source"]), retired_note(e["retired"]) ], "event:#{e['oid']}")
      end
      table_sheet("イベント", %w[Event 名称 名称(英) 種別 VISITNUM Visit\ ウィンドウ 繰り返し フォーム 出典 使用終了], rows,
                  [ 10, 22, 22, 11, 9, 26, 8, 30, 20, 24 ], edc: true)
    end

    def forms_sheet(evs)
      rows = @spec["forms"].map do |f|
        n = f["item_groups"].sum { _1["items"].size }
        visits = evs.select { event_form_refs(_1).to_h.key?(f["oid"]) }
                    .map { |e| e["oid"] + (t?(event_form_refs(e).to_h[f["oid"]]) ? "（使用終了）" : "") }.join(", ")
        edc_cell([ f["oid"], ja(f["name"]), en(f["name"]), (f["domains"] || []).join(", "), n, visits, ja(f["instructions"]),
                   src(f["source"]), f.fetch("origin", ""), retired_note(f["retired"]), t?(f["sdv"]) ? "○（全項目）" : "" ], "form:#{f['oid']}")
      end
      table_sheet("フォーム一覧", %w[Form 名称 名称(英) ドメイン 項目数 使用\ Visit 記入上の注意 出典 生成元 使用終了 SDV], rows,
                  [ 10, 22, 22, 10, 7, 22, 36, 20, 8, 24, 10 ], ai_col: 8, edc: true)
    end

    def items_sheet
      rows = []
      @spec["forms"].each do |f|
        no = 0
        f["item_groups"].each do |g|
          g["items"].each do |it|
            no += 1
            rng = it["range"] || {}
            rows << edc_cell([
              f["oid"], g["oid"] + (t?(g["repeating"]) ? " (繰返)" : ""), no, it["oid"],
              ja(it["label"]), en(it["label"]), dtype_text(it), it.fetch("length", ""),
              it.fetch("significant_digits", ""), it.fetch("codelist", ""), ja(it["unit"]),
              (t?(rng) ? "#{py(rng.fetch('min', ''))} - #{py(rng.fetch('max', ''))}" : ""),
              t?(it["required"]) ? "○" : "", it.fetch("show_if", ""), it.fetch("derivation", ""),
              it.fetch("control", "auto"), t?(it["identifiable"]) ? "○" : "", it.fetch("ai_exposure", "(既定)"),
              it.fetch("cdash", ""), sdtm_text(it), ja(it["help"]), src(t?(it["source"]) ? it["source"] : f["source"]),
              it.fetch("origin", f.fetch("origin", "")),
              retired_note(it["retired"]).then { _1.empty? && t?(f["retired"]) ? "（フォームが使用終了）" : _1 },
              t?(it["sdv"]) ? "○" : (t?(f["sdv"]) ? "○（フォーム）" : "")
            ], "item:#{f['oid']}.#{it['oid']}")
          end
        end
      end
      headers, rows, widths = without_sdtm(
        "SDTM 注釈",
        %w[Form Item\ Group No Item\ OID ラベル ラベル(英) データ型 桁数 小数桁 コードリスト 単位 ハードレンジ 必須 表示条件
           自動計算 入力方式 個人特定 AI\ 提供 CDASH SDTM\ 注釈 ヘルプ 出典 生成元 使用終了 SDV],
        rows, [ 8, 14, 5, 10, 22, 20, 12, 6, 6, 11, 8, 11, 5, 20, 20, 9, 7, 11, 9, 28, 20, 18, 7, 24, 11 ]
      )
      table_sheet("項目定義", headers, rows, widths, ai_col: headers.index("生成元"), edc: true)
    end

    def codelists_sheet
      rows = []
      @spec["codelists"].each do |c|
        ct = c["cdisc_ct"] || {}
        c["items"].each do |i|
          rows << edc_cell([ c["oid"], ja(c["name"]), c["data_type"], ct.fetch("codelist_code", ""), ct.fetch("version", ""),
                             i["code"], ja(i["decode"]), en(i["decode"]), i.fetch("submission_value", i["code"]), retired_note(i["retired"]) ],
                           "codelist:#{c['oid']}")
        end
      end
      # 割付の群のコードリスト（randomization.arms から自動。spec のコードリストの後。2026-12-17 のユーザーの決定）。2 段目からは段ごと。
      # レビューは割付の要素
      ArmCodelist.all(@spec).each do |arm|
        arm["items"].each do |i|
          rows << edc_cell([ arm["oid"], "#{ja(arm['name'])}（割付設計から自動）", arm["data_type"], "", "", i["code"], ja(i["decode"]),
                             en(i["decode"]), i["code"], "" ], "randomization")
        end
      end
      headers, rows, widths = without_sdtm("提出値", %w[Codelist 名称 型 CT\ Code CT\ 版 コード 表示(日) 表示(英) 提出値 使用終了],
                                           rows, [ 12, 20, 8, 10, 11, 16, 30, 28, 18, 24 ])
      table_sheet("コードリスト", headers, rows, widths, edc: true)
    end

    def test_visit(t)
      parts = []
      parts << (t["event"] + (t.key?("repeat") ? " #{py(t['repeat'])} 回目" : "")) if t.key?("event")
      parts << "#{py(t['row'])} 行目を評価" if t.key?("row")
      parts.empty? ? "" : "[#{parts.join(' / ')}] "
    end

    def checks_sheet
      rows = (@spec["edit_checks"] || []).map do |ec|
        tests = ec["tests"] || []
        tsum = tests.map { "#{py(_1['expect'])}: #{test_visit(_1)}" + py_json(_1["data"]) }.join("\n")
        edc_cell([ ec["oid"], ja(ec["name"]), ec.fetch("category", ""), ec["target"], ec.fetch("condition", ""),
                   ec["assert"], ja(ec["message"]), en(ec["message"]), ec.fetch("run_on", %w[entry batch]).join(", "),
                   t?(ec["deviation"]) ? "逸脱一覧" : "", t?(ec.fetch("active", true)) ? "有効" : "無効", tests.size, tsum,
                   src(ec["source"]), ec.fetch("origin", "") ], "check:#{ec['oid']}")
      end
      table_sheet("エディットチェック",
                  %w[Check 名称 区分 対象項目 前提条件 判定式（満たすべき条件） クエリ文(日) クエリ文(英) 実行 確認後 状態 テスト数
                     テストケース 出典 生成元],
                  rows, [ 12, 22, 11, 13, 20, 28, 34, 30, 10, 8, 6, 6, 48, 16, 7 ], ai_col: 14, edc: true)
    end

    # 割付設計（複数の割付は、群の項目・割付ごとの群か段と対象・設計・決まった群。DS-09 決定 22・23）
    def randomization_sheet
      rows = []
      rs = @spec["randomizations"]
      if t?(@spec["randomization"])
        design_rows(@spec["randomization"], rows)
      elsif t?(rs)
        rows << [ "群の項目", rs["cohort_item"] ] if t?(rs["cohort_item"])
        rs["list"].each do |e|
          st = e.fetch("stage", 1)
          rows << if st > 1
                    [ "割付 #{e['id']}", "#{st} 段目（再割付）。対象: #{Randomizations.target_text(e['target'], st)}" ]
          elsif t?(rs["cohort_item"])
                    [ "割付 #{e['id']}", "群（#{rs['cohort_item']} の値）: #{Array(e['cohorts']).join('・')}" ]
          else
                    [ "割付 #{e['id']}", "1 段目（すべての症例）" ]
          end
          design_rows(e, rows)
        end
        (rs["fixed_arms"] || []).each { rows << [ "決まった群（群 #{_1['cohort']}）", "#{_1['code']}: #{ja(_1['name'])}（割付なし）" ] }
      end
      rows << [ "注記", "割付表・乱数シードは本仕様書に含めない（非盲検統計担当者が EDC 画面で登録。URS-RND-010）" ] if rows.any?
      rows = [ %w[割付 なし] ] if rows.empty?
      table_sheet("割付設計", %w[項目 内容], rows.map { edc_cell(_1, "randomization") }, [ 22, 80 ], edc: true) # 割付の要素は 1 つ（すべての行）
    end

    def design_rows(rz, rows)
      rows << [ "方法", METHODS.fetch(rz["method"], rz["method"]) + "（#{rz['method']}）" ]
      rows << [ "割付イベント", rz["trigger_event"] ]
      rows << [ "適格性フォーム", rz.fetch("eligibility_form", "") ]
      rz["arms"].each { rows << [ "群 #{py(_1['code'])}", "#{ja(_1['name'])}（比 #{py(_1['ratio'])}）" ] }
      rows << [ "ブロックサイズ", rz["block_sizes"].map { py(_1) }.join(", ") ] if t?(rz["block_sizes"])
      (rz["factors"] || []).each do |fct|
        lv = (fct["levels"] || []).map { "#{py(_1['code'])}: #{py(_1['condition'])}" }.join("; ")
        if lv.empty?
          k = Randomizations.arm_factor_stage(fct["item"])
          lv = if fct["item"] == "SYS.SITE" then "施設コード"
          elsif k then "#{k} 段目の群のコード"
          else "コードリストの各値"
          end
        end
        rows << [ "因子 #{fct['item']}", "重み #{py(fct.fetch('weight', 1))} / 水準 #{lv}" ]
      end
      return unless t?(rz["minimization"])

      m = rz["minimization"]
      rows << [ "最小化法", "不均衡指標 #{py(m.fetch('imbalance', 'range'))} / p_best #{py(m.fetch('p_best', ''))}" ]
    end
  end
end
