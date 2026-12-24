# frozen_string_literal: true

module Mcp
  module Tools
    # 承認済みの CRF ライブラリの一覧（DS-03 10 章。組み込む先の試験で spec.define が要る）
    module LibraryList
      module_function

      def call(call)
        keyword = call.args["keyword"].to_s.strip.downcase
        rows = Tools.read(call) do
          rel = LibraryForm.approved.order(:form_oid, version: :desc)
          if keyword.present?
            like = "%#{LibraryForm.sanitize_sql_like(keyword)}%"
            rel = rel.where("lower(form_oid) LIKE :q OR lower(name_ja) LIKE :q OR lower(coalesce(name_en, '')) LIKE :q", q: like)
          end
          rel.map { item(_1) }
        end
        items, next_cursor = Pager.new(call.args, conditions: { "study" => call.study.oid, "keyword" => keyword }).page(rows)
        [ { "total" => rows.size, "next_cursor" => next_cursor, "items" => items },
          I18n.t("mcp.tools.library_list", total: rows.size, count: items.size) ]
      end

      def item(form)
        { "form_oid" => form.form_oid, "version" => form.version, "name" => Tools.name_of(form),
          "description" => form.description.presence, "sha256" => form.content_sha256_hex }.compact
      end
    end
  end
end
