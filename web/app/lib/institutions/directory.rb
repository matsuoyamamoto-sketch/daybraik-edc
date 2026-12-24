# frozen_string_literal: true

module Institutions
  # 医療機関の辞書（DS-04 21 章）の読み取り: 今の辞書（入れ替え済み）、施設名の補完の検索、入れ替え待ちの辞書と今の辞書の増減。
  # 辞書は試験に属さない（RLS なし）。呼ぶ側が Db::Scope の中で、権限（検索は試験の site.manage、増減は institution.manage）を確かめる
  module Directory
    LIMIT = 20
    SAMPLES = 10
    COLUMNS = "i.code, i.name_ja, i.name_en, i.kind, i.prefecture_code, i.postal_code, i.address"
    # 公共データ利用規約（第1.0版）の出典（加工して作成したことは画面の文に書く）
    SOURCES = [
      { key: "code_list", url: "https://kouseikyoku.mhlw.go.jp/" },
      { key: "navii", url: "https://www.mhlw.go.jp/stf/seisakunitsuite/bunya/kenkou_iryou/iryou/newpage_43373.html" }
    ].freeze

    module_function

    def current = InstitutionImport.applied.first

    # 画面に出す出典（名前と URL）
    def sources = SOURCES.map { { label: I18n.t("institutions.sources.#{_1[:key]}"), url: _1[:url] } }

    # 施設名の補完の候補: 空白で区切った語をすべて含む行（施設名・フリガナ・英語名・医療機関コード・都道府県・所在地のどこか）。
    # 施設名が最初の語で始まるもの → 病院 → 名称の短いもの → 医療機関コードの順に 20 件まで
    def search(query, limit: LIMIT)
      terms = SearchText.terms(query)
      return [] if terms.sum(&:length) < 2

      where = terms.each_index.map { "strpos(i.search_text, $#{_1 + 1}) > 0" }.join(" AND ")
      rows = conn.select_all(<<~SQL.squish, "Institutions::Directory", terms)
        SELECT #{COLUMNS} FROM institutions i JOIN institution_imports ii ON ii.id = i.import_id AND ii.status = 'applied'
         WHERE #{where}
         ORDER BY strpos(i.search_text, $1) = 1 DESC, i.kind = 'hospital' DESC, char_length(i.name_ja), i.code
         LIMIT #{Integer(limit)}
      SQL
      rows.map { item(_1) }
    end

    # 入れ替え待ちの辞書（staged）と今の辞書（applied。なければ空）の増減: 件数と、それぞれ医療機関コードの順に 10 件までの例。
    # 変わるのは、同じ医療機関コードで施設名・英語名・種類・郵便番号・所在地のどれかが違う行
    def diff(staged, applied)
      binds = [ staged.id, applied&.id || 0 ]
      added = conn.select_all(<<~SQL.squish, "Institutions::Directory", binds).to_a
        SELECT #{COLUMNS}, count(*) OVER () AS total FROM institutions i
         WHERE i.import_id = $1 AND NOT EXISTS (SELECT 1 FROM institutions o WHERE o.import_id = $2 AND o.code = i.code)
         ORDER BY i.code LIMIT #{SAMPLES}
      SQL
      removed = conn.select_all(<<~SQL.squish, "Institutions::Directory", binds).to_a
        SELECT #{COLUMNS}, count(*) OVER () AS total FROM institutions i
         WHERE i.import_id = $2 AND NOT EXISTS (SELECT 1 FROM institutions n WHERE n.import_id = $1 AND n.code = i.code)
         ORDER BY i.code LIMIT #{SAMPLES}
      SQL
      changed = conn.select_all(<<~SQL.squish, "Institutions::Directory", binds).to_a
        SELECT #{COLUMNS}, o.name_ja AS old_name_ja, o.name_en AS old_name_en, count(*) OVER () AS total
          FROM institutions i JOIN institutions o ON o.import_id = $2 AND o.code = i.code
         WHERE i.import_id = $1
           AND (i.name_ja, i.name_en, i.kind, i.postal_code, i.address) IS DISTINCT FROM (o.name_ja, o.name_en, o.kind, o.postal_code, o.address)
         ORDER BY i.code LIMIT #{SAMPLES}
      SQL
      { added: summary(added), removed: summary(removed),
        changed: summary(changed) { |r| item(r).merge(old_name_ja: r["old_name_ja"], old_name_en: r["old_name_en"]) } }
    end

    def item(row)
      { code: row["code"], name_ja: row["name_ja"], name_en: row["name_en"], kind: row["kind"],
        prefecture: SearchText.prefecture_name(row["prefecture_code"]), postal_code: row["postal_code"], address: row["address"] }
    end

    def summary(rows, &each)
      { count: rows.first&.fetch("total").to_i, samples: rows.map { each ? each.call(_1) : item(_1) } }
    end

    def conn = ApplicationRecord.lease_connection
  end
end
