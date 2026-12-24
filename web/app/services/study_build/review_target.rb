# frozen_string_literal: true

module StudyBuild
  # レビュー（承認・差し戻し）の共通: 対象の改訂（最新の下書きの改訂だけ）と、要素の記録（キーと今のハッシュ）
  module ReviewTarget
    module_function

    # 最新の下書きの改訂。指定した改訂が最新でなければ STATE_CONFLICT（新しい改訂で確かめる）
    def latest!(study_id, revision)
      latest = StudyVersion.latest_draft(study_id) or raise ServiceError.new(:NOT_FOUND)
      return latest if latest.seq == revision
      raise ServiceError.new(:NOT_FOUND) unless StudyVersion.drafts.exists?(study_id:, seq: revision)

      raise ServiceError.new(:STATE_CONFLICT, I18n.t("study_build.review.not_latest", latest: latest.label))
    end

    # check: false は差し戻し（次の改訂を作ってから確かめる）
    def insert_items!(review, version, keys, check: true)
      hashes = SpecElement.where(study_id: version.study_id, version_id: version.id, element_key: keys).pluck(:element_key, :content_sha256).to_h
      rows = keys.map do |k|
        { study_id: version.study_id, review_id: review.id, element_key: k, content_sha256: hashes.fetch(k) }
      end
      SpecReviewItem.insert_all!(rows, returning: false)
      check_now! if check
    end

    # 承認・差し戻しのコミットの時点の確かめ（遅延の制約トリガ spec_reviews_check）を、ここで行う。済んだら遅延に戻す
    # （同じトランザクションで次のレビューを記録すると、要素を入れる前に確かめてしまうため。2026-12-12 に、差し戻しの後の承認のテストで見つけた）
    def check_now!
      connection = ApplicationRecord.lease_connection
      connection.execute("SET CONSTRAINTS spec_reviews_check IMMEDIATE")
      connection.execute("SET CONSTRAINTS spec_reviews_check DEFERRED")
    end
  end
end
