# frozen_string_literal: true

module DataCapture
  # 定義の版の spec_json の読み取り（DS-05 5 章、6 章）。フォームの記録は自分の定義の版（study_version_id）で描画・検証し、
  # 新しいフォームは試験の今の版（UAT・開発は最新の UAT 版、本番は最新の公開版。edc_study_version_id）で作る。
  #
  #   defn = DataCapture::Definition.for_version(version)     # 版ごとに覚える（spec_json は版の行で変わらない）
  #   defn.form("DM") / defn.item("DM", "AGE") / defn.event("SCR") / defn.event_forms("SCR") / defn.codes("CL.SEX")
  class Definition
    Item = Data.define(:form_oid, :group_oid, :repeating, :oid, :spec) do
      def key = "#{form_oid}.#{oid}"
      def data_type = spec["data_type"]
      def required? = spec["required"] == true
      def retired? = spec.key?("retired")
      def show_if = spec["show_if"].presence
      def derivation = spec["derivation"].presence
      def codelist = spec["codelist"]
    end

    CACHE_MAX = 32
    @cache = {}
    @mutex = Mutex.new

    class << self
      def for_version(version)
        key = [ version.id, version.json_sha256_hex ]
        @mutex.synchronize do
          entry = @cache.delete(key) # 使ったものを最後に置き直す（古いものから捨てる）
          @cache.shift if entry.nil? && @cache.size >= CACHE_MAX
          @cache[key] = entry || new(version.spec_json, version_id: version.id, label: version.label)
        end
      end

      # 試験の今の版（Db::Scope の中で呼ぶ）
      def current_version(study_id)
        id = ApplicationRecord.lease_connection.select_value("SELECT edc_study_version_id($1)", "DataCapture", [ study_id ])
        id && StudyVersion.find(id)
      end
    end

    attr_reader :spec, :version_id, :label

    def initialize(spec, version_id: nil, label: nil)
      @spec = spec
      @version_id = version_id
      @label = label
      @forms = (spec["forms"] || []).index_by { _1["oid"] }
      @events = (spec["events"] || []).index_by { _1["oid"] }
      @codelists = (spec["codelists"] || []).index_by { _1["oid"] }
      @items = {}
      @groups = {}
      @forms.each_value do |f|
        f["item_groups"].each do |g|
          g["items"].each do |it|
            item = Item.new(form_oid: f["oid"], group_oid: g["oid"], repeating: g["repeating"] == true, oid: it["oid"], spec: it)
            @items[item.key] = item
            @groups[item.key] = g["oid"]
          end
        end
      end
    end

    def study = spec["study"] || {}
    def events = spec["events"] || []
    def event(oid) = @events[oid]
    def form(oid) = @forms[oid]
    def item(form_oid, item_oid) = @items["#{form_oid}.#{item_oid}"]
    def items_of(form_oid) = @items.values.select { _1.form_oid == form_oid }
    def codelist(oid) = @codelists[oid]

    # EC-DSL の _groups（FORM.ITEM → 項目グループ）
    def ecdsl_groups = @groups

    def form_retired?(oid) = form(oid)&.key?("retired") || false

    # イベントで使うフォーム: [[フォーム OID, その Visit で使用終了か], ...]（要素は OID か {form, retired}）
    def event_forms(event_oid)
      (event(event_oid)&.dig("forms") || []).map do |e|
        e.is_a?(Hash) ? [ e["form"], e.key?("retired") || form_retired?(e["form"]) ] : [ e, form_retired?(e) ]
      end
    end

    # 新しく作れるフォーム（使用終了でない）
    def usable_form?(event_oid, form_oid) = event_forms(event_oid).any? { |f, retired| f == form_oid && !retired }

    # 症例の登録のときに開く Visit（種類が log の、使用終了でないイベント。spec の順。2026-12-13 のユーザーの決定: 有害事象・併用薬は
    # 同意の後いつでも起こるため、「Visit を開く」を押さずに入力できるようにする）
    def auto_open_events = events.select { _1["type"] == "log" && !_1.key?("retired") }.map { _1["oid"] }

    # 行ごとに入力完了にするフォームか（DS-05 決定 12。DB の edc_form_row_level と同じ）: log の Visit のフォームで、繰り返しの項目グループが
    # あるもの（spec の検査が log の Visit のフォームを繰り返しの項目グループ 1 つだけに限る）
    def row_level?(event_oid, form_oid)
      event(event_oid)&.dig("type") == "log" && (form(form_oid)&.dig("item_groups") || []).any? { _1["repeating"] == true }
    end

    # そのフォームを使うイベント（DS-06 4.2 の参照の解決）
    def events_using(form_oid) = events.select { |e| event_forms(e["oid"]).any? { |f, _| f == form_oid } }

    # 選択肢: [{code: "Y", decode: {...}, retired: bool}]。コードは文字列にする（DB の value と同じ）
    def codes(codelist_oid)
      (codelist(codelist_oid)&.dig("items") || []).map do |c|
        { "code" => c["code"].to_s, "decode" => c["decode"], "retired" => c.key?("retired") }
      end
    end

    def codelist_integer?(codelist_oid) = codelist(codelist_oid)&.dig("data_type") == "integer"

    def registration = study.dig("subjects", "registration") || "after_consent"

    # 症例の日付の項目（DS-05 4.2。'FORM.ITEM'。なければ nil）。治療終了・完了・中止がフォームの入力完了で変わるか
    def consent_date_ref = study.dig("subjects", "consent_date")
    def treatment_end_ref = study.dig("subjects", "treatment_end")
    def observation_end = study.dig("subjects", "observation_end")
    def observation_end_by_form? = observation_end.present?

    # Visit の予定（DS-05 7.2）の入力の猶予日数（許容範囲の終わりから入力期限まで。省略時は 14 日。2026-12-15 のユーザーの決定）
    def entry_grace_days = study.dig("visit_schedule", "entry_grace_days") || 14

    # 症例が終了した後に新しく開けるイベントか（spec ガイド 5.2。省略時は follow_up・log）
    def allow_after_end?(event_oid)
      e = event(event_oid) or return false
      e.key?("allow_after_end") ? e["allow_after_end"] == true : %w[follow_up log].include?(e["type"])
    end
  end
end
