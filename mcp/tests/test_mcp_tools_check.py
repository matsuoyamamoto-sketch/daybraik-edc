"""mcp_tools_check の検査規則が違反を検出することの確認（わざと壊した定義を使う）。

    python mcp/tests/test_mcp_tools_check.py
"""
import copy
import sys
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from mcp_tools_check import SRC, check  # noqa: E402

BASE = yaml.safe_load(SRC.read_text(encoding="utf-8"))


def tool(doc, name):
    return next(t for t in doc["tools"] if t["name"] == name)


def case_prod_direct(d):            # R03 本番で即時反映
    tool(d, "spec_plan")["x-edc"]["envs"]["production"] = "direct"
    tool(d, "spec_apply")["x-edc"]["envs"]["production"] = "direct"


def case_arm_in_output(d):          # R12 割付群
    t = tool(d, "subject_list")
    t["outputSchema"]["properties"]["items"]["items"]["properties"]["arm"] = {"type": "string"}


def case_real_date(d):              # R13 実日付
    tool(d, "form_data_get")["outputSchema"]["properties"]["visit_date"] = {"type": "string", "format": "date"}


def case_no_filter(d):              # R11 絞り込み条件
    t = tool(d, "data_listing")
    del t["x-edc"]["filter_required"]


def case_filter_missing_anyof(d):   # R11 絞り込み条件なし
    t = tool(d, "subject_list")
    del t["inputSchema"]["anyOf"]


def case_page_too_big(d):           # R10 件数上限
    tool(d, "form_data_get")["inputSchema"]["properties"]["page_size"] = {"type": "integer", "maximum": 500}


def case_not_paged(d):              # R11 臨床データの非ページング
    tool(d, "data_listing")["x-edc"]["paged"] = False


def case_apply_extra_input(d):      # R05 apply の入力
    t = tool(d, "site_apply")
    t["inputSchema"] = {"type": "object", "additionalProperties": False, "required": ["study", "plan_id", "plan_digest"],
                        "properties": {"study": {"type": "string"}, "plan_id": {"type": "string"},
                                       "plan_digest": {"type": "string"}, "force": {"type": "boolean"}}}


def case_orphan_plan(d):            # R04 apply のない plan
    d["tools"] = [t for t in d["tools"] if t["name"] != "user_apply"]


def case_pair_mismatch(d):          # R04 plan と apply の環境の不一致
    tool(d, "user_apply")["x-edc"]["envs"]["production"] = "draft"


def case_no_study(d):               # R07 study 必須
    tool(d, "site_list")["inputSchema"]["required"] = []


def case_open_input(d):             # R08 閉じた入力
    tool(d, "query_stats")["inputSchema"]["additionalProperties"] = True


def case_too_many_drafts(d):        # R18 limits との整合
    tool(d, "query_draft_plan")["inputSchema"]["properties"]["drafts"]["maxItems"] = 100


def case_dup_name(d):               # R01 名前の重複
    d["tools"].append(copy.deepcopy(tool(d, "whoami")))


def case_bad_schema(d):             # R16 スキーマの妥当性
    tool(d, "kri_get")["inputSchema"]["properties"]["sites"] = {"type": "list"}


def case_no_request_id(d):          # R09 request_id
    tool(d, "role_list")["outputSchema"]["required"] = ["roles"]


def case_unknown_permission(d):     # R02 権限
    tool(d, "kri_get")["x-edc"]["permission"] = "kri.write"


CASES = {
    case_prod_direct: "本番で即時反映",
    case_arm_in_output: "'arm'",
    case_real_date: "実日付",
    case_no_filter: "filter_required: true",
    case_filter_missing_anyof: "必須の絞り込み条件",
    case_page_too_big: "page_size の maximum",
    case_not_paged: "paged: true",
    case_apply_extra_input: "apply の入力",
    case_orphan_plan: "対応する apply ツールがありません",
    case_pair_mismatch: "envs が user_plan と一致しません",
    case_no_study: "study を必須",
    case_open_input: "additionalProperties: false",
    case_too_many_drafts: "query_drafts_max",
    case_dup_name: "重複",
    case_bad_schema: "JSON Schema として不正",
    case_no_request_id: "request_id",
    case_unknown_permission: "permissions にありません",
}


def main():
    r, _ = check(copy.deepcopy(BASE))
    ok = not r.errors
    print(f"{'OK' if ok else 'NG'}  正本はエラー 0 件")
    for fn, expect in CASES.items():
        d = copy.deepcopy(BASE)
        fn(d)
        r, _ = check(d)
        hit = any(expect in e for e in r.errors)
        ok &= hit
        print(f"{'OK' if hit else 'NG'}  {fn.__name__}: 「{expect}」を検出" + ("" if hit else f"  実際: {r.errors[:2]}"))
    print("\n結果:", "すべて合格" if ok else "不合格あり")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
