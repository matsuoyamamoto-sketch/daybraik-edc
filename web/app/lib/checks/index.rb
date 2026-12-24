# frozen_string_literal: true

module Checks
  # 版ごとのエディットチェックの索引（DS-06 3 章）。spec の edit_checks を、対象のフォーム・グループ、参照、いつ評価するかに分ける。
  # 版の spec は変わらないため、Definition と同じく版ごとに覚える
  #
  #   index = Checks::Index.for(defn)
  #   index.checks / index.check("EC.VS.001") / index.affected_by(["VS.SYSBP"], form_oid: "VS", run_on: "entry")
  class Index
    # data_keys … 評価の文脈に入れる値のキー（参照と、where の条件の中で左側の Visit を引き継ぐ参照。spec ガイド 8.2.2）
    # list_refs … 行ごとの値ではなく全行のリストとして使う式か（集計関数・where・in・this）。参照値の指紋の取り方に使う（4.4）
    # anchor_refs … in_window を使うチェックの、対象のフォームを含む Visit のウィンドウの起点（SYS.RANDDT・項目。DS-05 7.2）。
    #               起点の項目が変われば評価し直す
    Check = Data.define(:oid, :spec, :target_form, :target_item, :target_group, :repeating, :condition, :assertion, :refs,
                        :data_keys, :run_on, :active, :deviation, :uses_window, :anchor_refs, :list_refs, :parse_error) do
      def target = "#{target_form}.#{target_item}"
      def message = spec["message"]
      def entry? = active && run_on.include?("entry")
      def batch? = active && run_on.include?("batch")
      # 参照する項目（FORM.ITEM。Visit の指定を外す）
      def ref_bases = refs.map { _1.split("@").first }.uniq
    end

    LIST_FUNCS = %w[count sum max_freq is_unique this].freeze
    CACHE_MAX = 32
    @cache = {}
    @mutex = Mutex.new

    def self.for(defn)
      key = defn.version_id || defn.object_id
      @mutex.synchronize do
        entry = @cache.delete(key)
        @cache.shift if entry.nil? && @cache.size >= CACHE_MAX
        @cache[key] = entry || new(defn)
      end
    end

    attr_reader :defn, :checks

    def initialize(defn)
      @defn = defn
      @checks = (defn.spec["edit_checks"] || []).filter_map { build(_1) }
      @by_oid = @checks.index_by(&:oid)
    end

    def check(oid) = @by_oid[oid]

    # Visit ウィンドウ（in_window の文脈。spec ガイド 8.2.1）
    def windows = @windows ||= defn.events.select { _1["window"].present? }.to_h { [ _1["oid"], _1["window"] ] }

    # 保存で評価するチェック（DS-06 5 章）: 変わった項目を参照する・対象にする、対象のフォームが保存したフォーム、
    # 又は対象のフォームの表示条件が変わった項目を参照する（対象が非表示になれば void）
    def affected_by(changed, form_oid:, run_on: "entry")
      changed = changed.to_set
      @checks.select do |c|
        next false unless c.active && c.run_on.include?(run_on)

        c.target_form == form_oid || c.ref_bases.any? { changed.include?(_1) } || changed.include?(c.target) ||
          c.anchor_refs.any? { changed.include?(_1) } || show_if_refs(c.target_form).any? { changed.include?(_1) }
      end
    end

    # 割付日（SYS.RANDDT・2 段目からの SYS.RANDDT2…。DS-09 決定 23）を使う・割付日を起点にする in_window を使うチェック
    # （割付で評価し直す。DS-06 5 章）
    def using_randomization
      @checks.select do |c|
        c.active && (c.anchor_refs + c.refs).any? { EdcSpec::Randomizations.rand_date_stage(_1) }
      end
    end

    private

    def show_if_refs(form_oid)
      (@show_if_refs ||= {})[form_oid] ||= defn.items_of(form_oid).filter_map(&:show_if)
                                               .flat_map { DataCapture::Logic.refs(_1) }.map { _1.split("@").first }.uniq
    end

    def build(spec)
      form_oid, item_oid = spec["target"].to_s.split(".", 2)
      item = defn.item(form_oid, item_oid) or return nil

      exprs = [ spec["condition"].presence, spec["assert"] ].compact
      parsed = exprs.map { DataCapture::Logic.parse(_1) }
      nodes = parsed.compact.map(&:first)
      refs = parsed.compact.flat_map(&:last).uniq
      uses_window = nodes.any? { |n| Ecdsl.walk(n).any? { _1[0] == :call && _1[1] == "in_window" } }
      Check.new(oid: spec["oid"], spec:, target_form: form_oid, target_item: item_oid, target_group: item.group_oid,
                repeating: item.repeating, condition: spec["condition"].presence, assertion: spec["assert"], refs:,
                data_keys: (refs + inherited_keys(nodes)).uniq, run_on: Array(spec["run_on"] || %w[entry batch]),
                active: spec["active"] != false, deviation: spec["deviation"] == true, uses_window:,
                anchor_refs: uses_window ? window_anchors(form_oid) : [],
                list_refs: nodes.any? { |n| list_usage?(n) }, parse_error: parsed.any?(&:nil?))
    end

    # フォームを含む Visit のウィンドウの起点
    def window_anchors(form_oid)
      defn.events_using(form_oid).filter_map { windows.dig(_1["oid"], "anchor") }.uniq
    end

    # where の左側に Visit の指定があれば、条件の中の同じグループの参照はその Visit の値（例: TU.TUCLASS@SCR）
    def inherited_keys(nodes)
      nodes.flat_map do |n|
        Ecdsl.walk(n).select { _1[0] == :where }.flat_map do |w|
          base, ev = w[1][1].split("@", 2)
          next [] unless ev

          group = defn.ecdsl_groups[base]
          Ecdsl.refs_of(w[2]).reject { _1.include?("@") }.select { defn.ecdsl_groups[_1] == group }.map { "#{_1}@#{ev}" }
        end
      end
    end

    def list_usage?(node)
      Ecdsl.walk(node).any? do |x|
        x[0] == :where || (x[0] == :call && LIST_FUNCS.include?(x[1])) || (x[0] == :cmp && x[1] == "in")
      end
    end
  end
end
