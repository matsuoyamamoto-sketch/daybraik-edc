# frozen_string_literal: true

require "set"

module StudyBuild
  # レビュー画面の材料（DS-03 8.3 の 1、10.3）
  #
  #   ReviewHistory.baseline_contents(version, keys)   # => { キー => 「前」の内容 }（前にレビューで承認した内容か、AI が変える前の内容）
  #   ReviewHistory.baseline_from(study_id, start_id, keys)  # 同じ。起点の版（例: 要素を変えた改訂のもとの版）から遡る
  #   ReviewHistory.baseline_versions(study_id, start_id, keys)  # => { キー => 「前」の内容がある版の ID }
  #   ReviewHistory.library_matches(elements)          # => 承認済みのライブラリの内容と同じ要素のキーの集合
  module ReviewHistory
    module_function

    # もとにした版の鎖（based_on）を遡り、その要素が未レビューでなかった最も新しい版の内容を「前」にする。
    # 前にレビューで承認した内容（承認はハッシュごと）も、人が作った内容も、ここで見つかる。その版に要素がなければ（追加）nil。
    # 2026-12-12 に、承認済みの内容だけを見る形（人が作った要素を AI が変えたとき「前」がなかった）から変えた
    def baseline_contents(version, keys) = baseline_from(version.study_id, version.based_on_id, keys)

    # 起点の版から遡る。起点がなければ（最初の改訂）「前」はない
    def baseline_from(study_id, start_id, keys)
      found = baseline_versions(study_id, start_id, keys)
      StudyVersion.where(study_id:, id: found.values.uniq).each_with_object({}) do |v, out|
        elements = EdcSpec::Elements.split(v.spec_json).index_by(&:key)
        found.each { |key, vid| out[key] = elements[key]&.content if vid == v.id }
      end.compact
    end

    # 「前」の内容がある版の ID（キー → 版の ID。「前」がない要素は含めない）。差し戻しで要素を戻すとき、並びの位置もこの版から取る
    def baseline_versions(study_id, start_id, keys)
      return {} if keys.empty? || start_id.nil?

      parents = StudyVersion.where(study_id:).pluck(:id, :based_on_id).to_h
      chain = []
      id = start_id
      while id && !chain.include?(id)
        chain << id
        id = parents[id]
      end
      statuses = SpecElementReviewStatus.where(study_id:, version_id: chain, element_key: keys)
                                        .to_h { [ [ _1.version_id, _1.element_key ], _1 ] }
      keys.each_with_object({}) do |key, out|
        chain.each do |vid|
          st = statuses[[ vid, key ]]
          next if st&.needs_review

          out[key] = vid if st && !st.removed
          break
        end
      end
    end

    def library_matches(elements)
      hashes = LibraryForm.approved.pluck(:content_json).flat_map { LibraryContent.element_hashes(_1) }.to_set
      return Set.new if hashes.empty?

      elements.select { %w[form item check].include?(_1.kind) && hashes.include?(LibraryContent.comparable_hash(_1.kind, _1.content)) }
              .to_set(&:key)
    end
  end
end
