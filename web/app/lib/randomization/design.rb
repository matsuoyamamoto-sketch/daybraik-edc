# frozen_string_literal: true

module Randomization
  # 割付の設計（spec の randomization、群ごとの割付は randomizations の list の 1 つ。DS-09 4 章・決定 22）の読み取りと、画面に出す名前。
  # 群・因子の水準の判定は DB（rand_allocate・edc_rand_level）が行い、ここでは表示の名前だけを引く（決定 10）
  #
  #   Randomization::Design.all(defn)        # すべての割付（割付のない試験は []）。EdcSpec::Randomizations.designs の順
  #   Randomization::Design.any?(defn)       # 割付のある試験か
  #   design = Randomization::Design.for(defn, "RB")   # 割付 RB（id を省くと最初の割付。割付のない試験は nil）
  #   design.trigger_event / design.arm_name("A") / design.factor_label("DM.SEX") / design.value_label("DM.SEX", "M")
  class Design
    SITE_FACTOR = "SYS.SITE"

    attr_reader :spec, :defn, :id, :stage, :cohorts

    def self.all(defn)
      EdcSpec::Randomizations.designs(defn&.spec).filter_map do |e|
        e.design["method"].present? ? new(e.design, defn, id: e.id, stage: e.stage, cohorts: e.cohorts) : nil
      end
    end

    def self.any?(defn) = all(defn).any?

    def self.for(defn, id = nil)
      list = all(defn)
      id ? list.find { _1.id == id } : list.first
    end

    # 群ごとの割付の試験か（randomizations。割付が 1 つの試験は false）
    def self.cohorts?(defn) = EdcSpec::Randomizations.cohort_item(defn&.spec).present?

    # 群の名前（1 段目の割付の群と、割付のない群の決まった群。DS-09 決定 22。stage を渡すとその段の割付の群。決定 23）
    def self.arm_name(defn, code, stage: 1)
      arm = EdcSpec::Randomizations.arm_list(defn&.spec, stage).find { _1["code"] == code }
      arm ? DataCapture::Presenter.text(arm["name"]) || code : code
    end

    # 群の値の表示（群の項目の選択肢の名前。「B（パート B）」）
    def self.cohort_name(defn, code)
      form_oid, item_oid = EdcSpec::Randomizations.cohort_item(defn&.spec).to_s.split(".", 2)
      cl = item_oid && defn.item(form_oid, item_oid)&.codelist
      decode = cl && defn.codes(cl).find { _1["code"] == code.to_s }
      decode ? "#{code}（#{DataCapture::Presenter.text(decode['decode'])}）" : code.to_s
    end

    def initialize(spec, defn, id: EdcSpec::Randomizations::SINGLE_ID, stage: 1, cohorts: nil)
      @spec = spec
      @defn = defn
      @id = id
      @stage = stage
      @cohorts = cohorts
    end

    # 画面の割付の名前（群ごとの割付は「RB（群: B（パート B））」、2 段目からの割付は「R2（2 段目）」。割付が 1 つの試験は nil）
    def label
      return I18n.t("randomization.design_label_stage", id:, stage:) if stage > 1
      return nil if cohorts.nil?

      I18n.t("randomization.design_label", id:, cohorts: ListText.join(cohorts.map { Design.cohort_name(defn, _1) }, :comma))
    end

    def method_code = spec["method"]
    def trigger_event = spec["trigger_event"]
    def eligibility_form = spec["eligibility_form"].presence
    def arms = spec["arms"] || []
    def factors = spec["factors"] || []
    def list? = method_code == "list"

    def arm_name(code)
      arm = arms.find { _1["code"] == code }
      arm ? DataCapture::Presenter.text(arm["name"]) || code : code
    end

    def form_name(form_oid) = DataCapture::Presenter.text(defn.form(form_oid)&.dig("name")) || form_oid

    def factor_label(item)
      return I18n.t("randomization.site_factor") if item == SITE_FACTOR
      return I18n.t("randomization.arm_factor", stage: EdcSpec::Randomizations.arm_factor_stage(item)) if EdcSpec::Randomizations.arm_factor_stage(item)

      form_oid, item_oid = item.split(".", 2)
      DataCapture::Presenter.text(defn.item(form_oid, item_oid)&.spec&.dig("label")) || item
    end

    # 値の表示（選択肢はコードと表示名）
    def value_label(item, value)
      return value if value.nil? || item == SITE_FACTOR

      form_oid, item_oid = item.split(".", 2)
      cl = defn.item(form_oid, item_oid)&.codelist
      decode = cl && defn.codes(cl).find { _1["code"] == value.to_s }
      decode ? "#{value}（#{DataCapture::Presenter.text(decode['decode'])}）" : value
    end

    def method_label = I18n.t("randomization.methods.#{method_code}", default: method_code)

    # 因子の水準のコード（割付表の層の確かめ。DS-09 7 章）。levels があればそのコード、なければ選択肢のコード、
    # どちらもない（施設の因子・自由入力）なら nil（確かめない）。levels のある因子は DB の rand_list_upload も確かめる
    def level_codes(item)
      factor = factors.find { _1["item"] == item } or return nil
      return factor["levels"].map { _1["code"].to_s } if factor["levels"].is_a?(Array)
      return nil if item == SITE_FACTOR

      form_oid, item_oid = item.split(".", 2)
      cl = defn.item(form_oid, item_oid)&.codelist
      cl && defn.codes(cl).map { _1["code"].to_s }
    end
  end
end
