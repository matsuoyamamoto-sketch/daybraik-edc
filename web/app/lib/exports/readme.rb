# frozen_string_literal: true

module Exports
  # zip の README_ja.txt（DS-12 4.2: 列の説明と読み方）。文字コードは CSV と同じ（依頼の encoding）、改行は CRLF
  module Readme
    module_function

    # cutoff: カットオフを付けたデータの出力の Cutoff（決定 24。なければ nil）。sas: 読込プログラムのパス（形式に SAS を選んだとき。4.6）。
    # key_open: キーオープン（DS-09 8.1）の後のデータの出力。factors: 割付因子の数（層の列 STRAT1… の数）
    # formats: 記録の出力の形式（csv・pdf。15-6）。CSV を選んでいなければ CSV の説明を書かない
    # factor_names: 割付因子の名前（割付群の出力の STRAT1… の説明。15-8）
    # fixed_arms: 群ごとの割付で、割付のない群の決まった群がある（DS-09 決定 22。キーオープンの前も ARMCD・ARM がある）。
    # cohorts: 群ごとの割付（割付群の出力に割付の ID・段・群の列がある）。stages: 2 段目からの割付の段（同じ症例の再割付。DS-09
    # 決定 23。[2, 3] など。症例の表に段ごとの割付日・群の列がある）
    def text(kind:, encoding:, lang:, tz:, identifiable:, options: {}, arms: false, cutoff: nil, sas: nil, key_open: false, factors: 0,
             formats: %w[csv], factor_names: [], fixed_arms: false, cohorts: false, stages: [])
      records = Request::RECORDS.include?(kind)
      rand = kind == "rand_assignments"
      lines = { "data" => -> { data_lines(identifiable, key_open:) + key_open_lines(key_open, factors) + fixed_arm_lines(key_open, fixed_arms) +
                               stage_lines(stages, key_open ? :key_open : :data) + status_lines(options) + cutoff_lines(cutoff) },
                "dummy" => -> { dummy_lines(options, arms, factors) + stage_lines(stages, :dummy) }, "kri" => -> { kri_lines(tz) },
                "rand_assignments" => -> { rand_lines(factor_names, cohorts:, stages: stages.any?) } }
              .fetch(kind, -> { records ? record_lines(kind, identifiable, formats, lang) : [] }).call + sas_lines(sas, encoding, rand:)
      (header(encoding, lang, tz, records:, csv: formats.include?("csv"), kri: kind == "kri" || rand, encrypted: Password.required?(kind)) + lines + footer).join("\r\n") << "\r\n"
    end

    # records: 記録（監査証跡など）の出力。記録の日時の列の説明を入れる（データの出力には記録の日時の列がない。縦持ちをなくしたため）。
    # 記録の列の説明は下の「■ 列」（COLUMNS.csv はデータの出力だけ）。csv: CSV を含むか（記録は PDF だけの依頼もできる）。
    # kri: KRI の出力（15-7。列の説明は下の「■ 列」、値は集計値で日時・JSON の列はない）。割付群（15-8）も同じ説明
    # encrypted: zip にパスワードがある（7.7。ダミーデータのほか）
    def header(encoding, lang, tz, records:, csv: true, kri: false, encrypted: true)
      enc = encoding == "cp932" ? "Shift_JIS（cp932）。BOM なし" : "UTF-8（BOM 付き）"
      [
        "EDC の出力（DS-12）",
        "",
        "■ 共通",
        "- 1 つの zip のファイルは、すべて同じ抽出時点（manifest.json の snapshot_at）のデータです。",
        "- manifest.json に、出力番号・試験・使った版・抽出時点・出力日時・出力者・各ファイルの行数とハッシュ（SHA-256）・警告があります。",
        "- #{RecordPdf.file_name(lang)}（出力の記録）は、manifest.json の中身を人が読める形にした PDF です（ラベルの言語で書きます）。",
        "  manifest.json の SHA-256 と、ファイルが変わっていないかの確かめ方も載せています。",
        *(encrypted ? [ "- この zip はパスワード付き（AES-256）です。取り出したファイルにはパスワードがないので、組織が認めた保管先に置いてください。" ] : []),
        *(csv ? csv_header_lines(enc, lang, tz, records, kri) : []),
        ""
      ]
    end

    def csv_header_lines(enc, lang, tz, records, kri = false)
      return kri_header_lines(enc) if kri

      [
        "- CSV: 文字コード #{enc}、区切りはカンマ、改行は CRLF、カンマ・引用符・改行を含む値だけを引用符で囲む（RFC 4180）。1 行目は列名です。",
        (records ? "- 列の意味は下の「■ 列」にあります。" : "- 列のラベルは csv/meta/COLUMNS.csv にあります（言語: #{lang == 'en' ? '英語' : '日本語'}）。"),
        *(records ? [ "- 記録の日時（入力日時など）は UTC の ISO 8601（末尾 Z）と、出力者のタイムゾーン（#{tz}）での表示の 2 列です。" ] : []),
        (records ? "- 変更前後の値・条件などは JSON の文字で 1 つの列に入れています。" : "- 臨床の日付・日時の項目は入力したとおりの文字です（部分日付は 2026-05、2026 の形）。"),
        "- 値は入力したとおりに書いています。Excel で直接開くと、= + - @ で始まる値が式として扱われることや、",
        "  先頭の 0・長い数字が変わることがあります。Excel では「データ」→「テキストまたは CSV から」で読み込んでください。"
      ]
    end

    def kri_header_lines(enc)
      [
        "- CSV: 文字コード #{enc}、区切りはカンマ、改行は CRLF、カンマ・引用符・改行を含む値だけを引用符で囲む（RFC 4180）。1 行目は列名です。",
        "- 列の意味は下の「■ 列」にあります。施設番号は先頭の 0 を残すため、Excel では「データ」→「テキストまたは CSV から」で読み込んでください。"
      ]
    end

    # 割付群（15-8。DS-12 7.5）: ファイル・扱い・列（列の名前はキーオープンの後のデータの出力の SUBJECTS と同じ。決定 29）
    def rand_lines(factor_names, cohorts: false, stages: false)
      strata = factor_names.each_with_index.map { |name, i| "STRAT#{i + 1} #{name}" }
      cohort = cohorts || stages ? "RANDID 割付の ID（spec の randomizations の id）、RANDSTG 割付の段（1 = 1 段目、2 = 同じ症例の再割付の 2 段目）、" : ""
      cohort += "COHORT 群（群の項目の値）、" if cohorts
      cohorts ||= stages
      [
        "■ ファイル",
        "- csv/rand/ALLOCATIONS.csv: 割付群（1 行 = 1 割付。割り付けた順）。割り付けた全症例で、施設は選べません。",
        "- restore/ALLOCATIONS.jsonl: EDC の障害で割付が失われたときに、元の割付を入れ直すための記録（群と乱数値を含みます）。解析には使いません。",
        "",
        "■ 扱い",
        "- 非盲検のデータです。割付（非盲検）の画面の権限を持つ人のほかに渡さないでください。",
        "  ダウンロードは、依頼した本人が割付（非盲検）の画面の「出力」からだけ行え、監査証跡（export.download_unblinded）に残ります。",
        "",
        "■ 列",
        "- STUDYID 試験 ID、SITEID 施設番号、SUBJID 症例番号、RANDNO 割付番号、#{cohort}RANDDT 割付日（施設の日付。YYYY-MM-DD）、" \
        "STRATUM 層の名前、#{strata.any? ? "#{strata.join('・')}（割付因子の水準。因子の順#{cohorts ? '。ほかの割付の因子の列は空' : ''}）、" : ''}" \
        "ARMCD 群のコード、ARM 群の名前（出力に使った版の spec の日本語の欄の文字のまま）",
        ""
      ]
    end

    # KRI（15-7。DS-12 10 章）: ファイル・数え方・列
    def kri_lines(tz)
      [
        "■ ファイル",
        "- csv/kri/KRI.csv: 施設ごとの KRI（1 行 = 1 施設。施設番号の順）。集計値だけで、症例ごとの値・日付は含みません。",
        "- csv/kri/KRI_STUDY_MEDIAN.csv: 試験の中央値（1 行）。症例のいる施設の値の中央値です（値のない施設を除く）。",
        "  施設を選んだ依頼でも、試験全体の中央値です。",
        "",
        "■ 数え方",
        "- 基準日は抽出時点の出力者のタイムゾーン（#{tz}）の日付、猶予日数は #{Kri::Stats::GRACE_DAYS} 日です（manifest.json の kri）。画面の「KRI」・MCP の kri_get と同じ数え方です。",
        "- 期待フォーム: 開いてから猶予日数を過ぎた Visit の、spec のフォーム（使用終了のフォームを除く）。未入力はそのうち入力完了がないものです。",
        "- 期限超過の Visit: 予定の Visit で、許容範囲の終わりが基準日より前なのにまだない回です（スクリーニング中・スクリーニング脱落の",
        "  症例と、起点の日付のない症例を除く）。",
        "- 色や閾値は付けていません。試験の中央値と並べて見てください。",
        "",
        "■ 列",
        "- KRI.csv: SITEID 施設番号、SITE_NAME 施設名（ラベルの言語）、REF_DATE 基準日、GRACE_DAYS 猶予日数、SUBJECTS 症例数（すべての状態）、" \
        "EXPECTED_FORMS 期待フォーム、MISSING_FORMS 未入力フォーム、MISSING_FORM_RATE 未入力率（小数 3 桁。期待が 0 なら空）、DATA_POINTS 値の数、" \
        "QUERIES クエリの数（取り消しを除く）、QUERIES_PER_100 値 100 件あたりのクエリの数（小数 2 桁）、ANSWERED_QUERIES 回答のあったクエリの数、" \
        "MEDIAN_ANSWER_DAYS 発行から最初の回答までの日数の中央値（小数 1 桁）、DEVIATIONS 逸脱の数、OVERDUE_VISITS 期限超過の Visit の数",
        "- KRI_STUDY_MEDIAN.csv: REF_DATE 基準日、GRACE_DAYS 猶予日数、MISSING_FORM_RATE・QUERIES_PER_100・MEDIAN_ANSWER_DAYS・DEVIATIONS・" \
        "OVERDUE_VISITS 各指標の試験の中央値（値のある施設がなければ空）",
        ""
      ]
    end

    # 記録の出力（15-6。DS-12 6.7・12 章）: ファイルと列の意味
    RECORD_FILES = {
      "audit_trail" => [ [ "AUDIT", "監査証跡（1 行 = 1 記録。番号の順）",
                           "SEQ 番号、OCCURRED_UTC・OCCURRED_LOCAL 記録日時、ACTOR_TZ 操作者のタイムゾーン、ACTOR_LOGIN・ACTOR_NAME 操作者、" \
                           "CHANNEL 経路（web・mcp・system）、ORIGIN 発生源（human・ai_assisted・system）、ACTION・ACTION_LABEL 操作、" \
                           "TARGET_TYPE・TARGET_REF 対象、SUBJID・EVENT_OID・FORM_OID・ITEM_OID・ROW_NO 場所、OLD_VALUE・NEW_VALUE 変更前後の値（JSON）、" \
                           "MASKED 伏せた印（Y）、REASON 理由、REQUEST_ID 要求 ID、MCP_PLAN_ID plan、TEST_ROLE テスト用の役（UAT。施設番号/ロール）" ] ],
      "access_log" => [ [ "ACCESS_LOG", "アクセスログ（1 行 = 1 件。番号の順）",
                          "ID 番号、OCCURRED_UTC・OCCURRED_LOCAL 日時、EVENT・EVENT_LABEL 出来事、ACTOR_LOGIN 利用者、LOGIN_ATTEMPTED 入力されたログイン ID（失敗）、" \
                          "CHANNEL 経路、TOOL ツール・画面、SUBJIDS 返した症例の番号（空白区切り）、FILTERS 条件（JSON）、RETURNED 返したもの（JSON）、REQUEST_ID 要求 ID、CLIENT_IP・USER_AGENT 接続元" ] ],
      "queries" => [ [ "QUERIES", "クエリ（1 行 = 1 クエリ。取り消し・クローズを含む）",
                       "QUERY_NO 番号、SITEID・SUBJID・EVENT_OID・REPEAT_NO・FORM_OID・GROUP_OID・ROW_NO・ITEM_OID 場所、CHECK_OID チェック、ORIGIN 発生源、" \
                       "STATUS 状態、TEXT_JA・TEXT_EN 文面、RAISED_BY・RAISED_UTC・RAISED_LOCAL 発行、CHANNEL 経路、ANSWER_COUNT 回答の回数、" \
                       "REOPEN_COUNT 再オープンの回数、CLOSED_BY・CLOSED_UTC・CLOSED_LOCAL・CLOSE_KIND クローズ" ],
                     [ "QUERY_MESSAGES", "クエリのやりとり（1 行 = 1 件。クエリごとに時刻の順）",
                       "QUERY_NO クエリの番号、MSG_SEQ 順番、KIND 種類、CLOSE_KIND クローズの種類、BODY 本文、AUTHOR 書いた人、CREATED_UTC・CREATED_LOCAL 日時、CHANNEL 経路" ] ],
      "deviations" => [ [ "DEVIATIONS", "逸脱（1 行 = 1 件）",
                          "SITEID・SUBJID・EVENT_OID・REPEAT_NO・FORM_OID・ROW_NO 場所、CHECK_OID チェック、MESSAGE_JA・MESSAGE_EN 文面（出力に使う版の spec）、" \
                          "QUERY_NO クエリの番号、RECORDED_BY・RECORDED_UTC・RECORDED_LOCAL 記録、CURRENT_OUTCOME 今の判定（pass なら解消済み）" ] ],
      "signatures" => [ [ "SIGNATURES", "電子署名（1 行 = 1 署名。無効にした署名を含む）",
                          "SITEID・SUBJID 症例、TARGET_TYPE・TARGET_REF 対象、MEANING 意味、SIGNER_LOGIN・SIGNER_NAME 署名者、SIGNED_UTC・SIGNED_LOCAL 署名日時、" \
                          "CONTENT_SHA256 署名した内容のハッシュ、INVALIDATED_UTC・INVALIDATED_LOCAL・INVALIDATED_REASON 無効化" ] ],
      "release_history" => [ [ "RELEASE_HISTORY", "版の履歴と承認記録（UAT 版と公開版。作った順）",
                               "KIND 種類（uat・published）、SEQ・VERSION_LABEL 版、CREATED_UTC・CREATED_LOCAL・CREATED_BY 作成、DRAFT_SEQ 元の下書き、" \
                               "CHANGE_REASON 変更理由、PACKAGE_NO・MANIFEST_SHA256 公開パッケージ、REQUESTED_BY 申請者、AUTHORS 作成者（JSON）、" \
                               "APPROVER_LOGIN・APPROVER_NAME・APPROVED_UTC・APPROVED_LOCAL 承認（電子署名）、APPROVAL_SHA256 承認した内容のハッシュ、" \
                               "APPROVAL_COMMENT コメント、IMPACT_TOTAL 影響、MIGRATIONS_DONE・MIGRATIONS_TOTAL 移行" ] ]
    }.freeze

    def record_lines(kind, identifiable, formats, lang)
      files = RECORD_FILES.fetch(kind)
      lines = [ "■ ファイル" ]
      files.each { |name, what, _cols| lines << "- csv/records/#{name}.csv: #{what}。" } if formats.include?("csv")
      if formats.include?("pdf")
        lines << "- pdf/#{kind}_#{lang == 'en' ? 'en' : 'ja'}.pdf: 人が読む表（A4 横）。1 ページ目に条件、日時は出力者のタイムゾーンです。"
        lines << "  要求 ID などの機械のための列は CSV だけにあります。PDF は #{Records::PDF_MAX_ROWS} 行までです。"
      end
      if kind == "audit_trail"
        lines << (identifiable ? "- この出力は identifiable の項目の値を含みます（取り扱いに注意してください）。" :
                                 "- identifiable の項目（manifest.json の masked_items）の変更前後の値は空にし、MASKED = Y を付けています。")
      end
      lines << ""
      if formats.include?("csv")
        lines << "■ 列"
        files.each { |name, _what, cols| lines.push("- #{name}.csv: #{cols}") }
        lines << ""
      end
      lines
    end

    def data_lines(identifiable, key_open: false)
      masked = identifiable ? "この出力は identifiable の項目の値を含みます（取り扱いに注意してください）。" :
                              "identifiable の項目（manifest.json の masked_items）は列を残して値を空にしています。"
      [
        "■ ファイル",
        "- csv/wide/<データセット>.csv: 横持ち。フォームの繰り返さない項目グループは 1 行 = 症例 × Visit × 回、",
        "  繰り返す項目グループは 1 行 = 行（IGSEQ が行番号）。削除した行は入れていません。",
        "- csv/wide/SUBJECTS.csv: 症例（状態・テスト症例・登録日・割付日・治療終了日・観察終了日・同意撤回など）。" \
        "#{key_open ? '割付群も含みます（キーオープンの後）。' : '割付群は含みません。'}",
        "- csv/meta/DATASETS.csv・COLUMNS.csv・CODELISTS.csv: データセット、列（SAS の型・長さ・フォーマット）、コードリスト。",
        "",
        "■ 値の見方",
        "- 未実施（not done）の値は空で、NOTDONE 列に未実施の項目 OID（カンマ区切り）があります。",
        "- #{masked}",
        "- 伏せた値は空です（列は残しています）。",
        "- 同意撤回でデータを使わない症例は EXCLFL = Y です（データは消していません）。",
        "- 選択肢の項目はコードです。表示の言葉は CODELISTS.csv にあります（複数選択はコードをカンマでつないでいます）。",
        ""
      ]
    end

    # キーオープン（DS-09 決定 21・8.1）の後のデータの出力。症例の CSV に本当の割付の列がある
    def key_open_lines(key_open, factors)
      return [] unless key_open

      strat = factors.positive? ? "・STRAT1〜STRAT#{factors}（割付因子の水準のコード。列のラベルに因子の名前）" : ""
      [
        "■ キーオープン",
        "- この試験はキーオープン済みです（申請と承認の人と日時は manifest.json の key_open と #{RecordPdf.file_name('ja')} にあります）。",
        "- csv/wide/SUBJECTS.csv の ARMCD（群のコード）・ARM（群）・RANDNO（割付番号）#{strat}は本当の割付です。",
        "  割付していない症例（カットオフで割付日を空にした症例を含む）は空です。取り扱いに注意してください。",
        "- 群のコードと名前の対応は CODELISTS.csv の CL.ARM（割付群。spec の割付の群から作る）にあります。",
        ""
      ]
    end

    # 同じ症例の再割付（DS-09 決定 23）: 症例の表の段ごとの割付日（いつも）と群の列（ダミーとキーオープンの後）
    def stage_lines(stages, mode)
      return [] if stages.empty?

      names = ->(base) { stages.map { "#{base}#{_1}" }.join("・") }
      arms = "#{names.call('ARMCD')}・#{names.call('ARM')}・#{names.call('RANDNO')}"
      body = case mode
      when :key_open then [ "- #{arms} は段ごとの本当の割付（群のコード・群・割付番号）です。その段を割り付けていない症例は空です。",
                            "  群のコードと名前の対応は CODELISTS.csv の #{stages.map { EdcSpec::ArmCodelist.oid(_1) }.join('・')} にあります。" ]
      when :dummy then [ "- #{arms} は段ごとのダミーの群・割付番号です（対象の条件は見ず、前の段の群が対象の群から",
                         "  でたらめに選んでいます。本当の割付ではありません）。" ]
      else [ "- 段ごとの群の列（#{arms}）はキーオープンの後に付きます。" ]
      end
      [
        "■ 再割付（2 段目からの割付）",
        "- csv/wide/SUBJECTS.csv の #{names.call('RANDDT')} は段ごとの割付日（施設の日付。YYYY-MM-DD）です。",
        *body,
        "- 層の列 STRAT は段をまたいで番号を続けます（ほかの段・割付の因子の列は空）。",
        ""
      ]
    end

    # 群ごとの割付（DS-09 決定 22）の割付のない群の決まった群。キーオープンの前も ARMCD・ARM に入る
    def fixed_arm_lines(key_open, fixed_arms)
      return [] unless fixed_arms

      [
        "■ 割付のない群",
        "- csv/wide/SUBJECTS.csv の ARMCD・ARM には、割付のない群の症例の決まった群（spec の randomizations.fixed_arms）が入ります。",
        key_open ? "  割付のある群の症例は割り付けた群です。" : "  割付のある群の症例はキーオープンまで空です（RANDNO・STRAT の列はキーオープンの後に付きます）。",
        ""
      ]
    end

    # 入れたデータの入力の状態（決定 28）。既定は入力完了だけ、依頼で含めたときは入力中も入れて FORMSTAT 列を足す
    def status_lines(options)
      body = if options["include_in_progress"] == true
               [ "- 入力中のフォーム・行も入れています（依頼の条件 include_in_progress）。横持ちの FORMSTAT に入力の状態",
                 "  （complete = 入力完了、in_progress = 入力中）があります。log の Visit のフォーム（有害事象など）は行（1 事象）ごとの状態です。" ]
      else
               [ "- 入力完了のフォームだけを入れています。log の Visit のフォーム（有害事象など）は入力完了の行（1 事象）だけです。",
                 "  入力中のデータも要るときは、依頼で「入力中のデータも含める」を選んでください（FORMSTAT 列が付きます）。" ]
      end
      [ "■ 入力の状態", *body, "" ]
    end

    # ダミーデータ（決定 23）。ファイルの形はデータの出力と同じ
    def dummy_lines(options, arms, factors = 0)
      file_lines = data_lines(false).reject { _1.include?("identifiable") || _1.include?("伏せた値") || _1.include?("同意撤回でデータを使わない") }
      [
        "■ ダミーデータ",
        "- この zip は、入力に使っている版（manifest.json の study_version）の spec から作ったダミーデータです。EDC に入力されたデータではありません。",
        "- 値は入力の規則（範囲・選択肢・桁数・小数の桁・部分日付・表示の条件・自動計算・Visit の予定）を守ってでたらめに作りました。",
        "  エディットチェックは動かしていないため、チェックに合わない組み合わせもあります。",
        "- 症例 #{options['subjects']} 例（症例番号 DUMMY-001 から）、施設 #{options['site_count']}（施設番号 D01 から）。",
        "  Day 1（割付日。割付がなければ登録日）を作成日の前の 1 年に散らし、作成日より後の Visit は作っていません。",
        "  一部の症例はスクリーニング脱落・中止で、予定の Visit がすべて済んだ症例は完了です。",
        "- 欠測: 入力する項目の値のうち、およそ #{options['missing_rate']}% を空（未入力）か未実施にしています（自動計算の項目を除く）。",
        "- 繰り返す項目グループ（有害事象など）の行の数は、症例ごとに 0〜4 です。",
        "- 自由記載の項目は「項目名 番号」の形です。identifiable の項目（生年月日など）もダミーの値で、伏せていません。",
        *(arms ? [ "- csv/wide/SUBJECTS.csv の ARMCD・ARM・RANDNO#{factors.positive? ? "・STRAT1〜STRAT#{factors}" : ''} はダミーの群・割付番号・因子の水準です。",
                   "  本当の割付ではありません（群は spec の群の比で、水準は水準のコードからでたらめに選んでいます）。キーオープンの後の",
                   "  データの出力と同じ列です。群のコードと名前の対応は CODELISTS.csv の CL.ARM（割付群。spec の割付の群から作る）にあります。" ] : []),
        "- 同じ版・シード値（manifest.json の options.seed = #{options['seed']}）・作成日なら、同じデータになります。",
        "",
        *file_lines
      ]
    end

    # カットオフ（決定 24）。行と値の選び方と、直した値の印
    def cutoff_lines(cut)
      return [] unless cut

      [
        "■ カットオフ（#{cut.date.iso8601}）",
        "- 臨床の日付で切っています。日付がカットオフの日以前の行・値だけを入れ、DB の値は変えていません。",
        "  どの日付で切るかは spec の項目の cutoff_date（基準の日付）で決まります。部分日付は最も早い日で比べています。",
        "- 基準の日付は、cutoff_date: {items: [...]} に並べた項目と自分、ほかの項目はデータセットの基準の日付（cutoff_date: true）に対応します。",
        "  基準の日付がないデータセットは、同じ Visit（回）の基準の日付のうちいちばん早い日で切っています。",
        "- 日付がカットオフより後の値は空にし、行の値がすべて後なら行ごと外しています。",
        "- 終了の日付（spec の cutoff_end）がカットオフより後の行は、終了の日付を空にし、CUTONGO = Y（カットオフの時点で継続中）を付け、",
        "  spec で決めた項目を置き換えています（例: 継続中 = はい）。",
        "- 横持ちの CUTITEMS に、空にした・置き換えた項目の OID（カンマ区切り）があります。件数は manifest.json の cutoff にあります。",
        "- 日付がなく含めた行、部分日付でカットオフの前後どちらとも言えない行は、manifest.json の警告（cutoff_no_date・cutoff_partial）に数えています。",
        "- SUBJECTS.csv: 登録日がカットオフより後の症例は外しています。適格性確認日・割付日・治療終了日・観察終了日がカットオフより後なら",
        "  空にし、状態をその時点のもの（スクリーニング中・組み入れ・割付済み・治療終了（観察中））に戻しています。同意撤回と EXCLFL は今のままです。",
        *(cut.marked? ? [] : [ "- この版の spec に基準の日付（cutoff_date）がないため、日付では切っていません（manifest.json の警告 cutoff_unmarked）。" ]),
        ""
      ]
    end

    # SAS の読込プログラム（4.6・決定 3）
    def sas_lines(path, encoding, rand: false)
      return [] unless path

      session = encoding == "cp932" ? "日本語の SAS（文字コード shift-jis）" : "UTF-8 の SAS（Unicode サポート）"
      return rand_sas_lines(path, session) if rand

      [
        "■ SAS",
        "- #{path}: 読込プログラム。先頭の %let path= を zip を展開したフォルダに書き換えて実行すると、その下の sasdata フォルダに",
        "  横持ちの各データセットと SUBJECTS の sas7bdat、選択肢の書式のカタログ（formats.sas7bcat）ができます。",
        "- #{session}で実行してください。文字コードが違うと、最初に止まります。",
        "- sas/formats.sas: 選択肢の書式（PROC FORMAT。ラベルの言語）。読込プログラムが %include し、選択肢の項目に書式を付けます。",
        "- 変数の名前・型・長さ（バイト）・ラベルは csv/meta/COLUMNS.csv と同じです。ラベルは 256 バイトまでで、超えたものは切って",
        "  manifest.json の警告（sas_label_truncated）に数えています。日付・日時は文字のままです。",
        ""
      ]
    end

    # 割付群の読込プログラム（15-8）: ALLOCATIONS の sas7bdat だけ（選択肢の書式はなく、formats.sas は空の PROC FORMAT）
    def rand_sas_lines(path, session)
      [
        "■ SAS",
        "- #{path}: 読込プログラム。先頭の %let path= を zip を展開したフォルダに書き換えて実行すると、その下の sasdata フォルダに",
        "  ALLOCATIONS の sas7bdat ができます。",
        "- #{session}で実行してください。文字コードが違うと、最初に止まります。",
        "- sas/formats.sas: 書式（割付群には選択肢の書式がないため中身は空です）。読込プログラムが %include します。",
        "- 変数の名前とラベルは上の「■ 列」と同じで、すべて文字です。長さ（バイト）は値から決めています。",
        ""
      ]
    end

    def footer
      [ "以上" ]
    end
  end
end
