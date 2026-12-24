# frozen_string_literal: true

module StudyBuild
  # CRF ライブラリの内容（DS-03 10.1）。正規化した spec（spec_json）から、フォーム 1 つ分を取り出す
  #
  #   content, excluded = LibraryContent.extract(spec_json, "AE")
  #   # content  => { "form" => {...}, "codelists" => [...], "edit_checks" => [...] }（origin・source は外す）
  #   # excluded => 含めなかったチェックの OID（他のフォーム・SYS.*・Visit を参照する。登録時に一覧で知らせる）
  #   LibraryContent.from_fragment(yaml)   # => [content, excluded, errors]（フォーム 1 つ分の YAML。library_get の形）
  #   LibraryContent.element_hashes(content)   # => 要素（form・item・check）の内容のハッシュ（レビュー画面の印。10.3）
  module LibraryContent
    STRIP = %w[origin source].freeze
    FRAGMENT_KEYS = %w[forms codelists edit_checks].freeze

    module_function

    def extract(spec_json, form_oid)
      form = (spec_json["forms"] || []).find { _1["oid"] == form_oid } or return [ nil, [] ]
      used = form["item_groups"].flat_map { |g| g["items"].filter_map { _1["codelist"] } }.uniq
      codelists = (spec_json["codelists"] || []).select { used.include?(_1["oid"]) }
      checks, excluded = (spec_json["edit_checks"] || []).select { _1["target"].to_s.start_with?("#{form_oid}.") }
                                                        .partition { closed?(_1, form_oid) }
      content = { "form" => strip_form(form), "codelists" => codelists, "edit_checks" => checks.map { _1.except(*STRIP) } }
      [ content, excluded.map { _1["oid"] } ]
    end

    # 参照がそのフォームの中だけで閉じているか（SYS.*・他のフォーム・Visit の指定（@）を含まない）
    def closed?(check, form_oid)
      %w[assert condition].all? do |k|
        next true unless check.key?(k)

        _, refs = Ecdsl.parse(check[k])
        refs.all? { !_1.include?("@") && _1.start_with?("#{form_oid}.") }
      rescue Ecdsl::DslError
        false
      end
    end

    def strip_form(form)
      groups = form["item_groups"].map { |g| g.merge("items" => g["items"].map { _1.except(*STRIP) }) }
      form.except(*STRIP).merge("item_groups" => groups)
    end

    # フォーム 1 つ分の YAML（forms: [1 つ]、codelists、edit_checks）を、試験の形に包んで検査し、正規化して取り出す
    def from_fragment(yaml)
      frag, errors = EdcSpec::Loader.load(yaml)
      return [ nil, [], errors ] if frag.nil?

      extra = frag.keys - FRAGMENT_KEYS
      unless extra.empty? && frag["forms"].is_a?(Array) && frag["forms"].size == 1 && frag["forms"][0].is_a?(Hash)
        return [ nil, [], [ msg("fragment", I18n.t("library.register.fragment_shape")) ] ]
      end

      spec = wrap(frag)
      report = Engine.lint.run(spec, nil)
      return [ nil, [], report.errors ] unless report.ok?

      content, excluded = extract(EdcSpec::Normalize.call(spec, Engine.schema), frag["forms"][0]["oid"])
      [ content, excluded, [] ]
    end

    def wrap(frag)
      oid = frag["forms"][0]["oid"]
      { "spec_version" => Engine.schema.dig("properties", "spec_version", "const"),
        "study" => { "oid" => "LIBRARY", "name" => { "ja" => "CRF ライブラリ" }, "protocol" => { "number" => "-", "version" => "-" },
                     "regulatory_category" => "non_gcp", "blinding" => "open", "languages" => %w[ja en] },
        "codelists" => frag["codelists"] || [],
        # 検査のためだけの Visit。log の Visit の規則（繰り返しの項目グループ 1 つだけ。DS-05 決定 12）は、試験に取り込んで
        # log の Visit に置いたときに試験の spec の検査で確かめるため、ここでは規則のない scheduled にする
        "events" => [ { "oid" => "LIB", "name" => { "ja" => "ライブラリ" }, "type" => "scheduled", "forms" => [ oid ] } ],
        "forms" => frag["forms"], "edit_checks" => frag["edit_checks"] || [] }
    end

    # library_get の形（spec YAML の断片）
    def to_fragment(content)
      { "forms" => [ content["form"] ], "codelists" => content["codelists"], "edit_checks" => content["edit_checks"] }
    end

    # 要素の内容のハッシュ（origin・source を外して比べる。試験の要素も同じく外してから比べる）
    def element_hashes(content)
      spec = { "study" => {}, "forms" => [ content["form"] ], "edit_checks" => content["edit_checks"] }
      EdcSpec::Elements.split(spec).reject { _1.kind == "study" }.map { comparable_hash(_1.kind, _1.content) }
    end

    def comparable_hash(_kind, content) = EdcSpec::Jcs.sha256(content.except(*STRIP))

    def msg(where, text) = { "level" => "error", "where" => where, "msg" => text }
  end
end
