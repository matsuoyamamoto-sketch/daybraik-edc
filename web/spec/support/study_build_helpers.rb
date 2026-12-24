# frozen_string_literal: true

# 試験定義の構築（DS-03）のテストの準備
module StudyBuildHelpers
  SAMPLE = Rails.root.join("../spec/examples/sample_study.yaml")

  # 例の spec（架空の第 II 相二重盲検、GCP）を、試験の OID に合わせて返す
  def sample_yaml(oid) = SAMPLE.read.sub(/^  oid: EXAMPLE-001$/, "  oid: #{oid}")

  # spec を Ruby の値で変えて YAML に戻す（コメントは消える）
  def mutate_yaml(yaml)
    spec = EdcSpec::Loader.load(yaml).first or raise "読めない YAML"
    yield spec
    YAML.dump(spec)
  end

  def find_item(spec, form_oid, item_oid)
    spec["forms"].find { _1["oid"] == form_oid }["item_groups"].flat_map { _1["items"] }.find { _1["oid"] == item_oid }
  end

  # 構築の担当（spec.define）とレビュー（spec.review）。ロールのコードは例の spec の roles にあるもの（ないと plan がエラー）
  def builder!(study, permissions: %w[study.read spec.define], code: nil)
    user = create_user!
    code ||= if permissions.include?("spec.define") then "DM"
    elsif permissions.include?("spec.review") then "LEAD_DM"
    else "STAT"
    end
    @builder_roles ||= {}
    role = @builder_roles[[ study.id, code ]] ||= create_role!(study, code:, permissions:)
    grant!(user, role)
    user
  end

  def reviewer!(study) = builder!(study, permissions: %w[study.read spec.review])

  def mcp_ctx(user) = RequestContext.mcp(actor: user, request_id: Edc::Ids.request_id, mcp_plan_id: Edc::Ids.plan_id)

  def plan_spec(ctx, study, yaml, base: nil, reason: "プロトコル 1.0 からの作成", sources: [])
    Db::Scope.read(ctx, studies: [ study.id ]) do
      StudyBuild::PlanSpec.build(ctx, study: study.id, spec_yaml: yaml, base_revision: base, change_reason: reason,
                                      source_documents: sources)
    end
  end

  # plan を作って適用する（Result を返す）
  def apply_spec(ctx, study, yaml, base: nil, reason: "プロトコル 1.0 からの作成", sources: [], digest: nil)
    digest ||= plan_spec(ctx, study, yaml, base:, reason:, sources:).digest
    StudyBuild::ApplySpec.call(ctx, study: study.id, spec_yaml: yaml, base_revision: base, change_reason: reason,
                                    source_documents: sources, plan_digest: digest)
  end

  def apply_spec!(ctx, study, yaml, **args)
    result = apply_spec(ctx, study, yaml, **args)
    raise "適用できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  # Claude Code の MCP の spec_plan → spec_apply と同じ経路（plan を保存し、同じトランザクションで apply の印）で次の改訂を作る。
  # AI 支援の変更（経路 mcp）になる
  def mcp_apply_spec!(user, study, yaml, base:, reason: "AI の変更")
    ctx = mcp_ctx(user)
    input = { "spec_yaml" => yaml, "base_revision" => base, "change_reason" => reason, "source_documents" => [] }
    row = Db::Scope.write(ctx, studies: [ study.id ]) do
      plan = StudyBuild::PlanSpec.build(ctx, study: study.id, **input.transform_keys(&:to_sym))
      raise "plan にエラーがあります: #{plan.errors.map(&:to_h)}" unless plan.applicable?

      Mcp::PlanStore.create!(study_id: study.id, tool: "spec_plan", input:, base: Mcp::Tools::SpecPlan.base(plan),
                             changes: plan.change_rows, validation: Mcp::Tools::SpecPlan.validation(plan), applicable: true, client: "rspec")
    end
    result = StudyBuild::ApplySpec.call(ctx, study: study.id, **input.transform_keys(&:to_sym), plan_digest: row.base["plan_digest"]) do
      Mcp::PlanStore.apply!(study.id, row.number, row.digest)
    end
    raise "適用できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  def read_scope(study, &) = Db::Scope.read(RequestContext.system(global_read: true), studies: [ study.id ], &)

  # 公開版があることにする。UAT 版・公開版は DS-11 の関数（UAT 展開・取り込み・承認）だけが作るため、
  # それを作るまでは、最新の公開版の読み出しを、下書きの中身を持つ保存しない版に差し替える（plan の確かめだけに使う）
  def stub_published!(study, draft, label: "v1.0")
    attrs = draft.attributes.slice(*%w[spec_version spec_yaml spec_json yaml_sha256 json_sha256])
    published = StudyVersion.new(study_id: study.id, kind: "published", seq: 1, version_label: label, **attrs.symbolize_keys)
    allow(StudyVersion).to receive(:latest_published).and_call_original
    allow(StudyVersion).to receive(:latest_published).with(study.id).and_return(published)
    published
  end
end

RSpec.configure do |config|
  config.include StudyBuildHelpers
  # 原本のファイル（FileStore）は DB の取り消しでは消えないため、テスト用の保存先を終わりに消す
  config.after(:suite) { FileUtils.rm_rf(Rails.configuration.x.file_store_root) if Rails.env.test? }
end
