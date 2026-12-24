# frozen_string_literal: true

# 変更系の業務処理の骨格（DS-01 3.1）。画面のコントローラと MCP のハンドラは同じサービスを呼ぶ（URS-MCP-002）
#
#   1. authorize!        権限（Access::Policy）
#   2. validate!         入力の検証（型・範囲・状態・変更理由）
#   3. Db::Scope.write   トランザクション＋セッション変数
#   4. perform           変更
#   5. Audit.flush!      監査証跡（同じトランザクションの最後に 1 回）。0 件ならエラー（書き忘れの検出）
#   6. after_commit      コミット後（通知・後続ジョブ）
#
# 業務上のエラー（ServiceError）と DB の規則違反（Db::Errors）はトランザクションを取り消して Result.failure を返す。
# 想定外の例外はそのまま上げる（取り消され、画面は 500 と request_id を示す）。
class ApplicationService
  class MissingAudit < StandardError; end

  attr_reader :ctx

  def self.call(ctx, **args, &before) = new(ctx, **args).run(&before)

  def initialize(ctx)
    raise ArgumentError, "ctx は RequestContext で渡します" unless ctx.is_a?(RequestContext)

    @ctx = ctx
  end

  # before: 同じトランザクションで perform の前に行う処理。MCP の apply が mcp_plan_apply で plan に適用の印を付け、
  # このトランザクションの app.mcp_plan_id を入れる（DS-08 6.3）。失敗すれば変更ごと取り消され、plan は未適用のまま残る
  def run(&before)
    authorize!
    validate!
    value = Db::Scope.write(ctx, studies: target_study_ids, **scope_options) do
      before&.call
      v = perform
      raise MissingAudit, "#{self.class.name} が監査証跡を記録していません" if Audit.flush!.zero? && !audited_by_db?

      v
    end
    after_commit(value)
    Result.success(value)
  rescue ServiceError => e
    Result.failure(e.code, e.message, e.details)
  rescue ActiveRecord::StaleObjectError
    Result.failure(:STALE_OBJECT, I18n.t("errors.codes.STALE_OBJECT"))
  rescue ActiveRecord::StatementInvalid => e
    # DB の規則違反（トリガ・検査制約）は業務のエラーにする（Db::Errors）。それ以外はそのまま上げる
    Db::Errors.failure(e)
  end

  private

  def authorize! = raise(NotImplementedError, "#{self.class.name}#authorize!")
  def validate! = nil
  def target_study_ids = raise(NotImplementedError, "#{self.class.name}#target_study_ids")
  def scope_options = {}
  def perform = raise(NotImplementedError, "#{self.class.name}#perform")
  def after_commit(_value) = nil
  # 監査証跡を DB の関数・トリガだけが書く処理（施設の移動の申請、UAT 展開、値の保存など）は true にする
  def audited_by_db? = false
end
