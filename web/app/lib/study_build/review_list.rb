# frozen_string_literal: true

require "set"

module StudyBuild
  # 版の詳細の「AI の変更とレビュー」（DS-03 8.3・11 章）の材料。2026-12-12 のユーザーの選択で、クエリの AI 下書きの画面と同じ形
  # （一覧で行を選ぶと右にパネル、そこで要素ごとに承認か差し戻し）にした。
  #
  #   StudyBuild::ReviewList.new(version, actor_id: Current.actor.id, time: ->(t) { helpers.local_time(t) }).props
  #   # => { rows: [...], counts: { unreviewed:, approved:, rejected: }, human: [...] }
  #
  # - rows: この版の AI 支援要素（要素ごとに、読める置き場所と名前、最後に変えた改訂・人・経路、レビューの状態、「前」と今の属性の表）と、
  #   前の改訂で差し戻した要素（差し戻しの記録。差し戻した改訂へのリンク）。
  # - 状態: 未レビュー（unreviewed）・レビュー済み（approved）・差し戻し（rejected。差し戻した改訂の次の改訂で「前」の内容に戻した）
  # - 「前」は、要素を最後に変えた改訂のもとの版から遡って、未レビューでなかった最も新しい内容（ReviewHistory）。
  #   差し戻すと、この内容に戻る（RejectElement）
  # - human: 人が作った・変えた要素（画面では件数と、開くと一覧）
  class ReviewList
    REVIEWS_SQL = <<~SQL.squish
      SELECT i.element_key, i.content_sha256, r.result, r.reviewer_id, r.reviewed_at, r.comment, r.version_id
        FROM spec_review_items i
        JOIN spec_reviews r ON r.study_id = i.study_id AND r.id = i.review_id
       WHERE i.study_id = $1 AND i.element_key = ANY ($2::text[])
       ORDER BY r.reviewed_at, r.id
    SQL

    # この版より前の改訂での差し戻し
    REJECTED_SQL = <<~SQL.squish
      SELECT i.element_key, r.reviewer_id, r.reviewed_at, r.comment, r.version_id
        FROM spec_review_items i
        JOIN spec_reviews r ON r.study_id = i.study_id AND r.id = i.review_id AND r.result = 'rejected'
        JOIN study_versions v ON v.study_id = r.study_id AND v.id = r.version_id AND v.kind = 'draft'
       WHERE i.study_id = $1 AND v.seq < $2
       ORDER BY r.reviewed_at DESC, r.id DESC
    SQL

    HISTORY = 50

    def initialize(version, actor_id:, time:)
      @version = version
      @study_id = version.study_id
      @actor_id = actor_id
      @time = time
    end

    def props
      load!
      ai, human = @elements.partition(&:ai_assisted)
      rows = ai.map { ai_row(_1) }.sort_by { _1.delete(:order) } + history_rows
      { rows:, counts: %w[unreviewed approved rejected].to_h { |s| [ s.to_sym, rows.count { _1[:state] == s } ] },
        human: human.map { base_row(_1, @view) }.sort_by { _1.delete(:order) } }
    end

    private

    def t(key, **) = I18n.t("study_build.ai_changes.#{key}", **)

    def load!
      @view = SpecView.new(@version.spec_json)
      @elements = SpecElementReviewStatus.where(study_id: @study_id, version_id: @version.id).to_a
      @hashes = SpecElement.where(study_id: @study_id, version_id: @version.id).pluck(:element_key, :content_sha256).to_h
      # 前の改訂の差し戻しは下書きの改訂だけに出す（UAT 版・公開版の seq は下書きの改訂と別の数え方）
      @rejected = @version.kind == "draft" ? select_rows(REJECTED_SQL, [ @study_id, @version.seq ]).first(HISTORY) : []
      ids = @elements.map(&:changed_in_version_id) + @rejected.map { _1[4].to_i } + [ @version.id ]
      @versions = StudyVersion.where(study_id: @study_id, id: ids.uniq).index_by(&:id)
      @next_label = ->(v) { "r#{v.seq + 1}" if v.kind == "draft" }
      ai_keys = @elements.select(&:ai_assisted).map(&:element_key)
      @reviews = select_rows(REVIEWS_SQL, [ @study_id, PG::TextEncoder::Array.new.encode(ai_keys) ])
                 .map { |k, sha, result, by, at, comment, vid| { key: k, sha: unescape(sha), result:, by: by.to_i, at: parse(at), comment:, version_id: vid.to_i } }
                 .group_by { _1[:key] }
      user_ids = @elements.flat_map { [ _1.changed_by, *_1.unreviewed_authors ] } + @reviews.values.flatten.map { _1[:by] } +
                 @rejected.map { _1[1].to_i }
      @logins = User.where(id: user_ids.uniq).pluck(:id, :login).to_h
      @existed = existed_in_bases
      split = EdcSpec::Elements.split(@version.spec_json)
      @position = split.each_with_index.to_h { |e, i| [ e.key, i ] }
      @baseline = baselines(@elements.select(&:ai_assisted))
      current = split.index_by(&:key)
      @current = current.transform_values(&:content)
      @library = ReviewHistory.library_matches(ai_keys.filter_map { current[_1] })
    end

    def select_rows(sql, binds) = ApplicationRecord.lease_connection.select_rows(sql, "StudyBuild::ReviewList", binds)
    def unescape(sha) = ApplicationRecord.lease_connection.unescape_bytea(sha)
    def parse(at) = Time.zone.parse(at.to_s)

    # 「前」の内容。要素を最後に変えた改訂のもとの版から遡る（改訂ごとにまとめて引く）
    def baselines(elements)
      elements.group_by { @versions[_1.changed_in_version_id]&.based_on_id }.each_with_object({}) do |(start, group), out|
        out.merge!(ReviewHistory.baseline_from(@study_id, start, group.map(&:element_key)))
      end
    end

    # 変えた改訂のもとの版に、その要素が（削除の印でなく）あったか。作成・追加・変更・削除を分ける
    def existed_in_bases
      bases = @versions.values.filter_map(&:based_on_id).uniq
      return Set.new if bases.empty?

      SpecElement.where(study_id: @study_id, version_id: bases, element_key: @elements.map(&:element_key), removed: false)
                 .pluck(:version_id, :element_key).to_set
    end

    def base_row(e, view)
      place = view.place(e.element_key)
      v = @versions[e.changed_in_version_id]
      op = op_of(e, v)
      { key: e.element_key, group: place[:group], order: [ place[:order], @position.fetch(e.element_key, @position.size) ],
        name: place[:name], kind: I18n.t("study_build.kind_names.#{e.element_kind}"), op:, op_label: t("ops.#{op}"),
        changed: t("changed", label: v&.label || "-", by: @logins[e.changed_by] || "-", via: t("via.#{v&.channel}", default: ""),
                              op: t("ops.#{op}")) }
    end

    def op_of(e, v)
      return "remove" if e.removed
      return "create" if v.nil? || v.based_on_id.nil?

      @existed.include?([ v.based_on_id, e.element_key ]) ? "change" : "add"
    end

    def ai_row(e)
      key = e.element_key
      records = (@reviews[key] || []).select { _1[:sha] == @hashes[key] }.reverse
      state, record = state_of(e, records)
      old = @baseline[key]
      new = @current[key]
      shape = if new.nil? then "remove"
      elsif old.nil? then "add"
      else "change"
      end
      base_row(e, @view).merge(
        state:, state_label: t("states.#{state}"), decided: record && who_when(record[:by], record[:at]), comment: record&.[](:comment),
        rejected_in: (@version.label if state == "rejected"), reverted: (@next_label.call(@version) if state == "rejected"),
        link: nil, history: false,
        authors: e.needs_review ? ListText.join(e.unreviewed_authors.map { @logins[_1] }.compact, :comma) : "",
        own: e.needs_review && e.unreviewed_authors.include?(@actor_id), library_match: @library.include?(key), shape:, rows: @view.attr_rows(key, old, new),
        all: shape == "change" ? @view.attr_rows(key, nil, new) : []
      )
    end

    def state_of(e, records)
      return [ "approved", records.find { _1[:result] == "approved" } ] unless e.needs_review

      rejected = records.find { _1[:result] == "rejected" && _1[:version_id] == @version.id }
      rejected ? [ "rejected", rejected ] : [ "unreviewed", nil ]
    end

    # 前の改訂で差し戻した要素（その改訂の版で名前と「前」・差し戻した内容を示す）
    def history_rows
      @rejected.group_by { _1[4].to_i }.flat_map do |vid, records|
        v = @versions[vid] or next []
        view = SpecView.new(v.spec_json)
        contents = EdcSpec::Elements.split(v.spec_json).to_h { [ _1.key, _1.content ] }
        baseline = ReviewHistory.baseline_contents(v, records.map(&:first))
        records.map { |key, by, at, comment| history_row(v, view, key, contents[key], baseline[key], who_when(by.to_i, parse(at)), comment) }
      end
    end

    def history_row(v, view, key, new, old, decided, comment)
      place = view.place(key)
      shape = if new.nil? then "remove"
      elsif old.nil? then "add"
      else "change"
      end
      { key:, group: place[:group], name: place[:name], kind: I18n.t("study_build.kind_names.#{EdcSpec::Elements.kind_of(key)}"),
        op: shape, op_label: t("ops.#{shape}"), changed: t("rejected_in", label: v.label), state: "rejected",
        state_label: t("states.rejected"), decided:, comment:, rejected_in: v.label, reverted: @next_label.call(v), history: true,
        link: Rails.application.routes.url_helpers.study_version_path(@study_id, v.label, anchor: "elements"),
        authors: "", own: false, library_match: false, shape:, rows: view.attr_rows(key, old, new),
        all: shape == "change" ? view.attr_rows(key, nil, new) : [] }
    end

    def who_when(user_id, at) = ListText.join([ @logins[user_id] || "-", @time.call(at) ])
  end
end
