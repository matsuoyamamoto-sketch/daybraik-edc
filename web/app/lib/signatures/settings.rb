# frozen_string_literal: true

module Signatures
  # 試験の署名・SDV の設定（DS-10 3 章、決定 6）。DB の edc_sig_settings・edc_sdv_settings（最新の UAT 版又は公開版の spec。
  # 省略時は規制区分で決める）をそのまま読む（規則を Ruby と SQL の二重に持たない）。Db::Scope の中で呼ぶ
  #
  #   cfg = Signatures::Settings.for(study_id)
  #   cfg.subject_level? / cfg.form_level? / cfg.form_signed?("AE") / cfg.sdv_enabled
  module Settings
    SQL = "SELECT edc_sig_settings($1)::text, edc_sdv_settings($1)::text"
    MEANING_SQL = "SELECT edc_sig_meaning_text($1)::text"

    Config = Data.define(:sig_enabled, :level, :forms, :sdv_enabled, :full_first_subjects) do
      def subject_level? = sig_enabled && level == "subject"
      def form_level? = sig_enabled && level == "form"
      def form_signed?(form_oid) = form_level? && forms.include?(form_oid)
      def target_type = subject_level? ? "subject" : "form_instance"
    end

    module_function

    def for(study_id)
      sig, sdv = ApplicationRecord.lease_connection.select_rows(SQL, "Signatures", [ study_id ]).first
      sig = sig ? JSON.parse(sig) : {}
      sdv = sdv ? JSON.parse(sdv) : {}
      Config.new(sig_enabled: sig["enabled"] == true, level: sig["level"] || "subject", forms: Array(sig["forms"]),
                 sdv_enabled: sdv["enabled"] == true, full_first_subjects: sdv["full_first_subjects"].to_i)
    end

    # 署名の意味の文言（§11.50。DB の文言をそのまま画面・印刷に出す）。利用者の言語（なければ日本語）
    def meaning_text(meaning, locale = I18n.locale)
      text = ApplicationRecord.lease_connection.select_value(MEANING_SQL, "Signatures", [ meaning ])
      return meaning unless text

      Localized.text(JSON.parse(text), locale)
    end
  end
end
