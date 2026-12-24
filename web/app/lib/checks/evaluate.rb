# frozen_string_literal: true

require "digest"

module Checks
  # 評価単位ごとの判定（DS-06 4 章、決定 6）。評価単位は「対象のフォームの記録 × 行」（繰り返しでないグループは行 1、
  # 繰り返しグループは削除していない行ごと。削除した行は void）。対象の項目が表示条件で非表示なら void。
  # condition が真のときだけ assert を評価し、偽なら fail、どちらかが不明なら skip（spec ガイド 8.3）
  #
  #   units = Checks::Evaluate.units(check, data, defn)   # => [Unit, ...]
  module Evaluate
    Unit = Data.define(:check_oid, :form, :row_no, :outcome, :digest, :void_reason, :error) do
      def key = [ check_oid, form.id, row_no ]
    end

    module_function

    def units(check, data, defn, windows)
      data.forms_of(check.target_form).flat_map do |form|
        rows = data.live_rows(form, check.target_group, check.repeating)
        live = rows.each_with_index.map { |row_no, index| unit(check, data, defn, windows, form, row_no, index) }
        removed = check.repeating ? data.removed_rows(form, check.target_group) : []
        live + removed.map { void(check, form, _1, "row_removed") }
      end
    end

    def void(check, form, row_no, reason) = Unit.new(check_oid: check.oid, form:, row_no:, outcome: "void", digest: nil,
                                                     void_reason: reason, error: nil)

    def unit(check, data, defn, windows, form, row_no, index)
      return void(check, form, row_no, "target_hidden") if data.hidden?(form, check.target_group, row_no, check.target_item)

      ctx = context(check, data, defn, windows, form, index)
      outcome, error = run(check, ctx)
      Unit.new(check_oid: check.oid, form:, row_no:, outcome:, digest: digest(check, ctx, index), void_reason: nil, error:)
    end

    def context(check, data, defn, windows, form, index)
      ctx = check.data_keys.to_h { [ _1, data.resolve(_1, defn, form:) ] }
      ctx[Ecdsl::CTX_GROUPS] = defn.ecdsl_groups
      ctx.update(Ecdsl::CTX_EVENT => form.event.oid, Ecdsl::CTX_REPEAT => form.event.repeat_no, Ecdsl::CTX_WINDOWS => windows)
      ctx.update(Ecdsl::CTX_ROW => index + 1, Ecdsl::CTX_TARGET_GROUP => check.target_group) if check.repeating
      # in_window の起点（その Visit の window.anchor。割付日・登録日・項目。DS-05 7.2）
      anchor = check.uses_window && windows.dig(form.event.oid, "anchor")
      ctx[anchor] = data.resolve(anchor, defn, form:) if anchor
      ctx
    end

    # 式の誤り（spec の lint・テストが先に止める。評価の誤りは判定不能にして記録する）
    def run(check, ctx)
      return [ "skip", "parse" ] if check.parse_error

      [ Ecdsl.run_check(check.condition, check.assertion, ctx), nil ]
    rescue Ecdsl::DslError => e
      [ "skip", e.message ]
    end

    # 参照値の指紋（4.4）: 評価に使った参照の値をキーで並べた JSON の SHA-256。評価中の行と同じグループの参照は、行ごとの式では
    # その行の値（ほかの行の追加・削除で変わらない）、集計・where・in・this を使う式では全行の値。in_window は Visit・回・起点の日も入れる
    def digest(check, ctx, index)
      values = check.data_keys.sort.to_h do |k|
        v = ctx[k]
        if check.repeating && !check.list_refs && v.is_a?(Array) && ctx[Ecdsl::CTX_GROUPS][k.split("@").first] == check.target_group &&
           !k.include?("@")
          v = v[index]
        end
        [ k, v ]
      end
      if check.uses_window
        values["_event"] = ctx[Ecdsl::CTX_EVENT]
        values["_repeat"] = ctx[Ecdsl::CTX_REPEAT]
        anchor = ctx[Ecdsl::CTX_WINDOWS].dig(ctx[Ecdsl::CTX_EVENT], "anchor")
        values[anchor] = ctx[anchor] if anchor
      end
      Digest::SHA256.digest(JSON.generate(values))
    end
  end
end
