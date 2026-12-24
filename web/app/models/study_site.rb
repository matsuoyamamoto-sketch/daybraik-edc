# frozen_string_literal: true

# 試験の施設（DS-04 3.1・3.2、4 章）。RLS により試験スコープの中だけ見える。状態の遷移と登録中にする条件は DB のトリガも確かめる。
# 施設名・英語名・医療機関コードを持ち、試験の中で site.manage が直す（2026-12-16 のユーザーの決定で試験横断の施設マスタをなくした）。
# 施設の ID（site_id。付与・権限の判定が使う）は DB が id と同じ値を入れ、医療機関コードを入れなければ DB が S＋6 桁を付ける
#
#   pending（準備中）→ enrolling（登録中）⇄ enrollment_closed（登録終了）→ closed（終了）、pending ⇄ cancelled（中止。準備中に戻せる。
#   2026-12-16 のユーザーの決定。中止の間は読み取りだけ）
class StudySite < ApplicationRecord
  STATUSES = %w[pending enrolling enrollment_closed closed cancelled].freeze
  TRANSITIONS = {
    "pending" => %w[enrolling cancelled], "enrolling" => %w[enrollment_closed],
    "enrollment_closed" => %w[enrolling closed], "closed" => [], "cancelled" => %w[pending]
  }.freeze
  SITE_CODE = /\A[A-Z0-9][A-Z0-9-]{0,9}\z/
  INSTITUTION_CODE = /\A[0-9A-Za-z][0-9A-Za-z-]{0,19}\z/
  # S で始まる数字の医療機関コードは DB が付ける（医療機関コードのない施設。手では入れられない。DB のトリガも確かめる）
  AUTO_INSTITUTION_CODE = /\A[Ss][0-9]+\z/
  NAME_MAX = 200
  DEFAULT_TIMEZONE = "Asia/Tokyo"
  # 登録開始の条件の確認の印（DS-04 3.2・4.2。2026-12-16 に日付から印に変えた。日付は保管ファイルの書類が正本）
  CHECKS = %w[irb_approved head_approved contract_signed].freeze
  NAMES = %w[name_ja name_en].freeze
  ATTRIBUTES = (%w[institution_code] + NAMES + CHECKS + %w[timezone]).freeze # 一括で変えられる属性（施設番号は行の鍵）
  # 変更理由を求める遷移（登録再開・終了・中止・中止から戻す。2026-12-16 のユーザーの決定。ほかの遷移・追加・属性の変更は理由なし）
  REASON_TRANSITIONS = [ %w[enrollment_closed enrolling], %w[enrollment_closed closed], %w[pending cancelled], %w[cancelled pending] ].freeze

  belongs_to :study
  belongs_to :status_changer, class_name: "User", foreign_key: :status_changed_by, optional: true

  # 施設の選択肢（しぼり込み・招待・出力）に出す施設。中止した施設は施設一覧と詳細だけに出す（2026-12-16 のユーザーの決定）
  scope :selectable, -> { where.not(status: "cancelled") }

  def self.transition?(from, to) = TRANSITIONS.fetch(from.to_s, []).include?(to.to_s)
  def self.reason_required?(from, to) = REASON_TRANSITIONS.include?([ from.to_s, to.to_s ])

  # 医療機関コードのない施設のコード（DB のトリガと同じ。7 桁以上の ID は切り詰めない）
  def self.auto_institution_code(id) = format("S%06d", id)

  # 施設番号の自動の連番（3 桁。001 から。2026-12-16 のユーザーの決定）。used の数字だけの施設番号の最大の次（最大の次は used にない）
  def self.next_site_code(used) = format("%03d", used.grep(/\A[0-9]+\z/).map(&:to_i).max.to_i + 1)

  def display_name(locale = I18n.locale) = Localized.pick(name_ja, name_en, locale)
  def auto_institution_code = self.class.auto_institution_code(id)

  def pending? = status == "pending"
  def closed? = status == "closed"
  def cancelled? = status == "cancelled"
  def active? = %w[enrolling enrollment_closed].include?(status)
end
