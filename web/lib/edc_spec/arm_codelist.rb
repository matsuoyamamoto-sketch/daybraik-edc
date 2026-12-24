# frozen_string_literal: true

require_relative "randomizations"

module EdcSpec
  # 割付の群のコードリスト（2026-12-17 のユーザーの決定。DS-03 決定 32・DS-12 6.4）。1 段目の割付の群と割付のない群の決まった群
  # （EdcSpec::Randomizations.arm_list。群ごとの割付は DS-09 決定 22）から作り、spec の codelists には書かない（OID CL.ARM は予約。spec_lint の出力の名前の検査）。コード = 群のコード（ARMCD）、表示 = 群の名前（ARM）。
  # 版の画面のコードリスト・CRF 仕様書（Excel）のコードリストのシート・群の列のあるデータとダミーの出力（CODELISTS.csv・COLUMNS.csv・
  # SAS の書式 $CLARM）に、spec のコードリストの後に出す。Python 版は spec/tools/spec_lint.py の arm_codelist
  #
  # 2 段目からの割付（同じ症例の再割付。DS-09 決定 23）は段ごとに CL.ARM2…（名前は「割付群（2 段目）」）。OID は CL.ARM〜CL.ARM5 を予約する
  #
  #   EdcSpec::ArmCodelist.from(spec)            # 1 段目
  #   # => { "oid" => "CL.ARM", "name" => { "ja" => "割付群", "en" => "Arm" }, "data_type" => "text",
  #   #      "items" => [{ "code" => "A", "decode" => { "ja" => "XY-123 群", ... } }, ...] }（その段の割付のない spec は nil）
  #   EdcSpec::ArmCodelist.all(spec)             # すべての段（段の順）
  module ArmCodelist
    OID = "CL.ARM"
    NAME = { "ja" => "割付群", "en" => "Arm" }.freeze
    RESERVED = /\ACL\.ARM[2-5]?\z/

    def self.oid(stage = 1) = stage == 1 ? OID : "#{OID}#{stage}"
    def self.name(stage = 1) = stage == 1 ? NAME : { "ja" => "割付群（#{stage} 段目）", "en" => "Arm (stage #{stage})" }

    def self.from(spec, stage = 1)
      arms = Randomizations.arm_list(spec, stage)
      return nil if arms.empty?

      { "oid" => oid(stage), "name" => name(stage), "data_type" => "text",
        "items" => arms.map { |a| { "code" => a["code"], "decode" => a["name"] } } }
    end

    def self.all(spec) = Randomizations.stages(spec).filter_map { from(spec, _1) }
  end
end
