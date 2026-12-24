# frozen_string_literal: true

module Library
  # CRF ライブラリの登録（DS-03 10 章）。全体の library.manage。状態は draft（承認は登録者と別の人）
  #
  #   Library::Register.call(ctx, fragment_yaml:, description: nil)                  # フォーム 1 つ分の YAML
  #   Library::Register.call(ctx, study:, version: "u2" | "v1.0", form_oid:, description: nil)   # 試験の UAT 版・公開版から
  #   # => Result(value: { form: LibraryForm, excluded_checks: [...] })
  #
  # - origin・source は外す。チェックは参照がそのフォームの中だけで閉じているものだけ（含めなかったものは excluded_checks）
  # - 版は同じフォーム OID の最大＋1。同じ内容（ハッシュ）が承認済みならエラー
  class Register < ApplicationService
    def initialize(ctx, fragment_yaml: nil, study: nil, version: nil, form_oid: nil, description: nil)
      super(ctx)
      @yaml = fragment_yaml
      @study_id = study && Integer(study.respond_to?(:id) ? study.id : study, exception: false)
      @version_label = version.to_s
      @form_oid = form_oid.to_s
      @description = description.to_s.strip.presence
    end

    private

    def target_study_ids = [ @study_id ].compact

    def authorize!
      Access::Policy.authorize!(ctx, "library.manage")
      Access::Policy.authorize!(ctx, "study.read", study: @study_id) if @study_id
    end

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("library.register.source_required")) if @yaml.blank? == @study_id.nil?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("library.register.description_too_long")) if @description.to_s.length > 2000
    end

    def perform
      content, excluded, source_version = @yaml.present? ? from_yaml : from_version
      sha = EdcSpec::Jcs.sha256(content)
      if LibraryForm.approved.exists?(content_sha256: sha)
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("library.register.same_content"))
      end

      form = content["form"]
      version = (LibraryForm.where(form_oid: form["oid"]).maximum(:version) || 0) + 1
      record = ApplicationRecord.transaction(requires_new: true) do
        LibraryForm.create!(form_oid: form["oid"], version:, name_ja: form.dig("name", "ja"), name_en: form.dig("name", "en"),
                            description: @description, content_json: content, content_sha256: sha,
                            source_version_id: source_version&.id).reload # 登録者・日時は DB のトリガが入れる
      end
      Audit.record(action: "library_form.register", study: :global, target: record, target_ref: record.label,
                   new_value: { form_oid: record.form_oid, version:, content_sha256: record.content_sha256_hex,
                                source_version_id: source_version&.id, excluded_checks: excluded })
      { form: record, excluded_checks: excluded }
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STALE_OBJECT)
    end

    def from_yaml
      content, excluded, errors = StudyBuild::LibraryContent.from_fragment(@yaml)
      if content.nil?
        raise ServiceError.new(:INVALID_INPUT, I18n.t("library.register.invalid_fragment"),
                               { errors: errors.map { { "path" => _1["where"], "message" => _1["msg"] } } })
      end
      [ content, excluded, nil ]
    end

    def from_version
      version = find_version or raise ServiceError.new(:NOT_FOUND)
      content, excluded = StudyBuild::LibraryContent.extract(version.spec_json, @form_oid)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("library.register.form_not_found", form: @form_oid)) unless content

      [ content, excluded, version ]
    end

    # 登録の元は UAT 版又は公開版（DS-03 10.2）
    def find_version
      case @version_label
      when /\Au([0-9]+)\z/ then StudyVersion.find_by(study_id: @study_id, kind: "uat", seq: Regexp.last_match(1).to_i)
      when /\Av[0-9]+\.[0-9]+\z/ then StudyVersion.find_by(study_id: @study_id, kind: "published", version_label: @version_label)
      end
    end
  end
end
