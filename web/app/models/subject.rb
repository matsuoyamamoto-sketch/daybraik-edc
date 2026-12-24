# frozen_string_literal: true

# 症例（DS-05 3 章、4 章）。RLS により試験スコープの中だけ見える。
# 番号・登録日・初めの状態は DB のトリガが付ける（Subjects::Register は施設だけを渡す）。更新できるのは状態と日付の列だけ（列の権限）。
# 施設（study_site_id）は移動の関数（subject_transfer。DS-05 4.1）だけが変える。
# 治療終了（treatment_ended）と治療終了日はフォームの入力完了で DB が決める（DS-05 4.2）。spec に observation_end があれば完了・中止も
class Subject < ApplicationRecord
  STATUSES = %w[screening enrolled randomized treatment_ended completed discontinued screen_failed].freeze
  ENDED = %w[completed discontinued screen_failed].freeze
  # 画面で行う遷移（割付 enrolled → randomized は DS-09 の割付だけ。訂正は終了 → 元の状態）
  TRANSITIONS = {
    "screening" => %w[enrolled screen_failed],
    "enrolled" => %w[completed discontinued],
    "randomized" => %w[completed discontinued],
    "treatment_ended" => %w[completed discontinued],
    "screen_failed" => %w[screening]
  }.freeze
  BY_FORM = %w[completed discontinued].freeze # observation_end のある試験でフォームから変わる状態

  belongs_to :study
  belongs_to :study_site
  belongs_to :registered_study_site, class_name: "StudySite"
  has_many :event_instances, -> { order(:id) }

  def ended? = ENDED.include?(status)
  def withdrawn? = consent_withdrawn_on.present?

  # システム値の日付（SYS.ENRLDT・SYS.RANDDT・2 段目からの割付日 SYS.RANDDT2…（rand_dates。DS-09 決定 23））。ほかは nil
  def system_date(ref)
    return enrolled_on if ref == "SYS.ENRLDT"

    stage = EdcSpec::Randomizations.rand_date_stage(ref) or return nil
    stage == 1 ? randomized_on : rand_dates.to_h[stage.to_s]&.then { Date.iso8601(_1) }
  end

  # 訂正（終了 → 元の状態）で戻す状態。治療終了・割付済みかは治療終了日・割付日で決まる（DB のトリガと同じ）
  def correction_target
    return "screening" if status == "screen_failed"
    return "treatment_ended" if treatment_ended_on

    randomized_on ? "randomized" : "enrolled"
  end

  # 画面で選べる遷移（割付は除く。訂正は戻す状態の 1 つだけ）。observation_end のある試験（by_form）では完了・中止とその訂正は出さない
  def transitions(by_form: false)
    list = ended? ? [ correction_target ] : TRANSITIONS.fetch(status, [])
    return list unless by_form

    BY_FORM.include?(status) ? [] : list - BY_FORM
  end
end
