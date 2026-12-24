# frozen_string_literal: true

require "digest"
require "set"

module StudyBuild
  # 取り込みの計画（DS-03 4.1 の ①〜⑦、6 章、7 章）。何も保存しない
  #
  #   result = StudyBuild::PlanSpec.call(ctx, study:, spec_yaml:, base_revision:, change_reason:, source_documents: [])
  #   result.value  # => StudyBuild::Plan
  #   StudyBuild::PlanSpec.build(ctx, study:, ...)   # 既にある Db::Scope の中で（適用 ApplySpec が同じ計算をやり直す）
  #
  # - ① 安全な読み込み（EdcSpec::Loader）② スキーマ ③ lint・EC 構文・EC テスト（EdcSpec::Lint）
  #   ④ 正規化 ⑤ 要素とハッシュ ⑥ 差分（基準の改訂と）⑦ 移行の分類（もとにした公開版と）
  # - 画面の plan は保存しない。適用の時に同じ入力から計算し直し、plan_digest が画面で確かめたものと同じかを確かめる
  #   （DS-03 4.1 は「画面も mcp_plans に保存」としたが、DDL の mcp_plans は MCP の経路だけに限るため。DS-03 0.4 の解釈）
  class PlanSpec
    STUDY_CLOSED = %w[closed archived disposed].freeze

    def self.call(ctx, study:, **args)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      Access::Policy.authorize!(ctx, "spec.define", study: study_id)
      plan = Db::Scope.read(ctx, studies: [ study_id ]) { build(ctx, study: study_id, **args) }
      Result.success(plan)
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    end

    def self.build(ctx, study:, spec_yaml:, base_revision:, change_reason:, source_documents: [])
      new(ctx, study:, spec_yaml:, base_revision:, change_reason:, source_documents:).build
    end

    def initialize(ctx, study:, spec_yaml:, base_revision:, change_reason:, source_documents:)
      @ctx = ctx
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @yaml = spec_yaml.to_s
      @base_revision = base_revision.nil? || base_revision == "" ? nil : Integer(base_revision)
      @reason = change_reason.to_s.strip
      @sources = Array(source_documents).map { _1.to_s.strip }.reject(&:empty?)
    end

    def build
      study = Study.find_by(id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      plan = Plan.new(study:, base_revision: @base_revision, change_reason: @reason, source_documents: @sources,
                      spec_yaml: @yaml, channel: @ctx.channel)
      check_request(plan)
      load_versions(plan)

      spec, load_errors = EdcSpec::Loader.load(@yaml)
      load_errors.each { plan.error(_1["where"], _1["msg"]) }
      return plan.finish if spec.nil?

      report = Engine.lint.run(spec, @yaml)
      report.errors.each { plan.error(_1["where"], _1["msg"]) }
      report.warnings.each { plan.warning(_1["where"], _1["msg"]) }
      report.infos.each { plan.info(_1["where"], _1["msg"]) }
      plan.ai_count = report.ai_count.values.sum
      return plan.finish unless report.ok?

      plan.spec = spec
      plan.spec_json = EdcSpec::Normalize.call(spec, Engine.schema)
      check_study(plan)
      split_elements(plan)
      diff(plan)
      check_access(plan)
      check_protocol(plan)
      count_unreviewed(plan)
      plan.finish
    end

    private

    def check_request(plan)
      plan.error("change_reason", I18n.t("study_build.plan.reason_length")) unless @reason.length.between?(5, 1000)
      plan.error("source_documents", I18n.t("study_build.plan.sources_invalid")) if @sources.size > 20 || @sources.any? { _1.length > 200 }
      plan.error("study", I18n.t("study_build.plan.study_closed", status: plan.study.status)) if STUDY_CLOSED.include?(plan.study.status)
    end

    # 基準の改訂（楽観ロック。DS-03 3.2）と、もとにした公開版
    def load_versions(plan)
      latest = StudyVersion.latest_draft(@study_id)
      plan.latest_revision = latest&.seq
      if @base_revision.nil? ? latest : latest&.seq != @base_revision
        plan.stale = true
        plan.error("base_revision", I18n.t("study_build.plan.stale", base: @base_revision ? "r#{@base_revision}" : "-",
                                                                     latest: latest ? "r#{latest.seq}" : "-"))
      end
      plan.base = @base_revision && StudyVersion.find_by(study_id: @study_id, kind: "draft", seq: @base_revision)
      plan.published_base = StudyVersion.latest_published(@study_id)
    end

    # 試験の属性は spec では変えない（7.1）
    def check_study(plan)
      st = plan.spec_json["study"]
      plan.error("study.oid", I18n.t("study_build.plan.oid_mismatch", spec: st["oid"], study: plan.study.oid)) if st["oid"] != plan.study.oid
      if st["regulatory_category"] != plan.study.regulatory_category
        plan.error("study.regulatory_category", I18n.t("study_build.plan.attribute_mismatch", name: "regulatory_category",
                                                                                              spec: st["regulatory_category"], study: plan.study.regulatory_category))
      end
      return if Engine::BLINDING[st["blinding"]] == plan.study.blinding

      plan.error("study.blinding", I18n.t("study_build.plan.attribute_mismatch", name: "blinding", spec: st["blinding"],
                                                                                study: plan.study.blinding))
    end

    # ⑤ 要素とハッシュ。前の改訂にあって今の spec にない要素は削除の印（印は以後の改訂にも引き継ぐ）
    def split_elements(plan)
      live = EdcSpec::Elements.split(plan.spec_json)
      bad = live.map(&:key).reject { EdcSpec::Elements::KEY_FORMAT.match?(_1) }
      bad.each { plan.error(_1, I18n.t("study_build.plan.key_format", key: _1)) }
      if EdcSpec::Jcs.dump(plan.spec_json).include?("\\u0000")
        plan.error("spec", I18n.t("study_build.plan.nul_char"))
      end
      now = live.map(&:key).to_set
      base_keys = plan.base ? SpecElement.where(study_id: @study_id, version_id: plan.base.id).pluck(:element_key, :element_kind) : []
      removed = base_keys.reject { |k, _| now.include?(k) }.map do |key, kind|
        EdcSpec::Elements.removed(key, kind, removed_path(key, kind))
      end
      plan.elements = live + removed
    end

    def removed_path(key, kind)
      name = key.split(":", 2).last
      case kind
      when "study", "randomization" then kind
      when "item" then "forms/#{name.sub('.', '/items/')}"
      when "check" then "edit_checks/#{name}"
      else "#{kind}s/#{name}"
      end
    end

    # ⑥ 差分（基準の改訂と）⑦ 移行の分類（もとにした公開版と）
    def diff(plan)
      base_elements = plan.base ? EdcSpec::Elements.split(plan.base.spec_json) : []
      plan.base_elements = base_elements
      plan.changes = EdcSpec::Diff.changes(base_elements, plan.elements)
      plan.changes.flat_map { |c| c.notes.map { [ c.path, _1 ] } }.each { |path, note| plan.warning(path, note) }

      # origin: ai を外せない（8.2。DB のトリガも拒む）
      base_by_key = base_elements.to_h { [ _1.key, _1 ] }
      plan.elements.each do |e|
        b = base_by_key[e.key]
        next unless b && !e.removed && b.declared_origin == "ai" && e.declared_origin != "ai"

        plan.error(e.path, I18n.t("study_build.plan.origin_ai", key: e.key))
      end

      return unless plan.published_base

      pub = EdcSpec::Elements.split(plan.published_base.spec_json)
      plan.migrations = EdcSpec::Diff.changes(pub, plan.elements).to_h { [ _1.key, _1 ] }
      plan.migrations.each_value do |m|
        next unless m.breaking?

        plan.error(m.path, I18n.t("study_build.plan.not_allowed", summary: m.summary, label: plan.published_base.label))
      end
    end

    # ロール（7.1、DS-11 7.3）: EDC の試験のロールはすべて spec にあること。全施設の付与があるロールは site_scoped にできない。
    # 変わるロールの有効な付与の数は警告で示す
    def check_access(plan)
      spec_roles = (plan.spec_json["roles"] || Engine.standard_roles).to_h { [ _1["code"], _1 ] }
      edc_roles = Role.where(study_id: @study_id).to_a
      active = RoleAssignment.active.where(study_id: @study_id).to_a
      edc_roles.each do |role|
        sr = spec_roles[role.code]
        next plan.error("roles", I18n.t("study_build.plan.role_missing", code: role.code)) if sr.nil?

        all_site = active.count { _1.role_id == role.id && _1.site_id.nil? }
        if sr["site_scoped"] && !role.site_scoped && all_site.positive?
          plan.error("roles/#{role.code}", I18n.t("study_build.plan.role_site_scoped", code: role.code, count: all_site))
        end
      end
      role_ids = edc_roles.to_h { [ _1.code, _1.id ] }
      plan.changes.each do |c|
        next unless c.kind == "role" && c.op == "change"

        n = active.count { _1.role_id == role_ids[c.key.delete_prefix("role:")] }
        plan.warning(c.path, I18n.t("study_build.plan.role_grants", count: n)) if n.positive?
      end
    end

    # 7.2: spec が指すプロトコルの版が登録されていなければ警告（公開の申請では前提条件のエラー。DS-11）。spec に原本の SHA-256
    # （study.protocol.sha256）があれば、その版の使用可の本文のどれかと同じか（DS-03 9 章。2026-12-14）
    def check_protocol(plan)
      protocol = plan.spec_json.dig("study", "protocol") || {}
      version = protocol["version"].to_s
      docs = ProtocolDocument.current.where(study_id: @study_id, doc_kind: "protocol", protocol_version: version)
      return plan.warning("study.protocol.version", I18n.t("study_build.plan.protocol_missing", version:)) unless docs.exists?

      sha = protocol["sha256"]
      return if sha.nil? || docs.where(scan_status: "clean").any? { _1.sha256_hex == sha }

      plan.warning("study.protocol.sha256", I18n.t("study_build.plan.protocol_sha256_mismatch", version:, sha256: "#{sha[0, 12]}…"))
    end

    # 適用したときに未レビューになる AI 支援要素の数（8.1 の規則。DB のトリガと同じ判定を先に行う）。未レビューの AI 支援を人が直したら
    # 引き継ぐが、基準の改訂で差し戻した内容（決定 13）と、前に AI 支援でなかった内容に戻したものは引き継がない（2026-12-12）
    def count_unreviewed(plan)
      approved = approved_hashes
      base_rows = plan.base ? SpecElement.where(study_id: @study_id, version_id: plan.base.id).index_by(&:element_key) : {}
      unsettled = lambda do |e|
        prev = base_rows[e.key]
        prev && prev.content_sha256 != e.sha256 && prev.ai_assisted && !approved.include?([ e.key, prev.content_sha256 ])
      end
      candidates = plan.elements.select(&unsettled)
      rejected = candidates.any? ? rejected_hashes(plan.base.id) : Set.new
      human = candidates.any? ? human_hashes(candidates.map(&:key)) : Set.new
      plan.unreviewed = plan.elements.count do |e|
        prev = base_rows[e.key]
        ai = if prev && prev.content_sha256 == e.sha256 then prev.ai_assisted
        else
               prev_unreviewed = unsettled.call(e) && !rejected.include?([ e.key, prev.content_sha256 ]) &&
                                 !human.include?([ e.key, e.sha256 ])
               e.declared_origin == "ai" || @ctx.channel == "mcp" || prev_unreviewed
        end
        ai && !approved.include?([ e.key, e.sha256 ])
      end
      plan.warning("origin", I18n.t("study_build.plan.unreviewed", count: plan.unreviewed)) if plan.unreviewed.positive?
    end

    REJECTED_SQL = <<~SQL.squish
      SELECT i.element_key, i.content_sha256 FROM spec_review_items i
        JOIN spec_reviews r ON r.study_id = i.study_id AND r.id = i.review_id AND r.result = 'rejected'
       WHERE i.study_id = $1 AND r.version_id = $2
    SQL

    def rejected_hashes(version_id)
      conn = ApplicationRecord.lease_connection
      conn.select_rows(REJECTED_SQL, "StudyBuild::PlanSpec", [ @study_id, version_id ]).to_set do |key, sha|
        [ key, conn.unescape_bytea(sha) ]
      end
    end

    # 前に AI 支援でなかった内容（人が作った内容）のキーとハッシュ
    def human_hashes(keys)
      SpecElement.where(study_id: @study_id, element_key: keys, ai_assisted: false).distinct.pluck(:element_key, :content_sha256).to_set
    end

    APPROVED_SQL = <<~SQL.squish
      SELECT i.element_key, i.content_sha256 FROM spec_review_items i
        JOIN spec_reviews r ON r.study_id = i.study_id AND r.id = i.review_id AND r.result = 'approved'
       WHERE i.study_id = $1
    SQL

    def approved_hashes
      conn = ApplicationRecord.lease_connection
      conn.select_rows(APPROVED_SQL, "StudyBuild::PlanSpec", [ @study_id ]).to_set do |key, sha|
        [ key, conn.unescape_bytea(sha) ]
      end
    end
  end
end
