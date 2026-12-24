# frozen_string_literal: true

module StudyBuild
  # CRF 仕様書（Excel・PDF）の改訂履歴のシートの行（DS-03 決定 11。2026-12-13 のユーザーの選択: 出す版までのすべての版）。
  # 版の記録（study_versions）から作る。変えた要素の数は、その版で中身が変わった要素（spec_elements の changed_in_version_id が
  # その版。消した要素も含む）。spec は丸ごと読まず、プロトコルとスペック版だけを取り出す
  #
  #   StudyBuild::RevisionHistory.new(version, time: ->(at) { … }, who: ->(user) { … }).rows
  #   # => [{ "版" => "r1", "種類" => "下書き", "作成日時" => …, "作成者" => …, "経路" => "画面", "基にした版" => "", "プロトコル" => "EX-001 v1.0",
  #   #       "スペック版" => "0.1", "変えた要素" => 42, "変更理由" => "初版" }, …]（古い順）
  class RevisionHistory
    COLUMNS = [
      Arel.sql("spec_json #>> '{study,protocol,number}' AS p_number"),
      Arel.sql("spec_json #>> '{study,protocol,version}' AS p_version"),
      Arel.sql("spec_json ->> 'spec_version' AS spec_version")
    ].freeze

    def initialize(version, time:, who:)
      @version = version
      @time = time
      @who = who
    end

    def rows
      versions = StudyVersion.where(study_id: @version.study_id).where(id: ..@version.id).order(:id).includes(:creator)
                             .select(:id, :study_id, :seq, :kind, :version_label, :created_at, :created_by, :channel, :change_reason, :based_on_id,
                                     *COLUMNS)
      changed = SpecElement.where(study_id: @version.study_id, version_id: versions.map(&:id))
                           .where("changed_in_version_id = version_id").group(:version_id).count
      labels = versions.to_h { [ _1.id, _1.label ] } # 基にした版は前の版（同じ一覧の中）
      versions.map do |v|
        { "版" => v.label, "種類" => I18n.t("study_build.kinds.#{v.kind}"), "作成日時" => @time.(v.created_at), "作成者" => @who.(v.creator).to_s,
          "経路" => I18n.t("study_build.channels.#{v.channel}"), "基にした版" => labels[v.based_on_id].to_s,
          "プロトコル" => [ v.p_number, v.p_version && "v#{v.p_version}" ].compact.join(" "), "スペック版" => v.spec_version.to_s,
          "変えた要素" => changed.fetch(v.id, 0), "変更理由" => v.change_reason.to_s }
      end
    end
  end
end
