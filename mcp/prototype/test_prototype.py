"""MCP サーバ試作の自動テスト（Claude Code を使わずに、クライアントの動きを再現する）

  python mcp/prototype/test_prototype.py

1. メタデータ（RFC 9728 / RFC 8414）と 401 応答
2. 認可要求の拒否（未登録クライアント・リダイレクト URI 不一致・PKCE なし・plain）
3. 認可コード＋PKCE の正常系、code_verifier の誤り、認可コードの再利用、リフレッシュトークンの回転
4. MCP: initialize / tools/list / 4 ツール（出力はサーバ側で outputSchema 検証済み）
5. AI ビュー: 実日付を返さない、相対日・部分日付・伏せ字・マスク・起点の種類
6. 権限: スコープ不足・権限のない試験・絞り込みなし・未実装ツール
7. ログにトークンやパスワードが残らない
"""
from __future__ import annotations

import base64
import hashlib
import http.client
import json
import re
import secrets
import socket
import sys
import tempfile
import threading
import urllib.parse
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import server  # noqa: E402

FX = yaml.safe_load((HERE / "fixtures.yaml").read_text(encoding="utf-8"))
CLIENT = FX["clients"][0]
REDIRECT = CLIENT["redirect_uris"][0]
PW = {u["login"]: u["password"] for u in FX["users"]}
REAL_DATE = re.compile(r"(19|20)\d{2}[-/]\d{2}")

fails = 0


def check(name, ok, detail=""):
    global fails
    print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
    fails += not ok


class Client:
    def __init__(self, port):
        self.port = port
        self.host = f"127.0.0.1:{port}"

    def req(self, method, path, body=None, headers=None, form=False):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        h = {"Host": self.host, **(headers or {})}
        if form:
            body = urllib.parse.urlencode(body)
            h["Content-Type"] = "application/x-www-form-urlencoded"
        elif body is not None:
            body = json.dumps(body)
            h["Content-Type"] = "application/json"
        c.request(method, path, body=body, headers=h)
        r = c.getresponse()
        data = r.read()
        c.close()
        return r.status, dict(r.getheaders()), data

    def json(self, method, path, **kw):
        st, h, d = self.req(method, path, **kw)
        return st, h, (json.loads(d) if d else None)


def pkce():
    v = secrets.token_urlsafe(48)[:64]
    return v, base64.urlsafe_b64encode(hashlib.sha256(v.encode()).digest()).rstrip(b"=").decode()


def authorize_qs(challenge, **over):
    q = {"response_type": "code", "client_id": CLIENT["client_id"], "redirect_uri": REDIRECT,
         "code_challenge": challenge, "code_challenge_method": "S256", "state": "st-123",
         "scope": "edc.read edc.build edc.admin edc.data edc.query"}
    q.update(over)
    return "/oauth/authorize?" + urllib.parse.urlencode({k: v for k, v in q.items() if v is not None})


def login(cl: Client, user="dm.test", password=None, challenge=None):
    """認可画面でログインし、(status, Location のクエリ) を返す"""
    st, h, d = cl.req("GET", authorize_qs(challenge))
    rid = re.search(r'name="rid" value="([^"]+)"', d.decode()).group(1)
    st, h, d = cl.req("POST", "/oauth/authorize", {"rid": rid, "login": user,
                                                  "password": PW[user] if password is None else password,
                                                  "action": "allow"}, form=True)
    loc = h.get("Location", "")
    return st, dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(loc).query)), d


def get_token(cl: Client, user="dm.test"):
    v, c = pkce()
    _, q, _ = login(cl, user, challenge=c)
    st, _, tok = cl.json("POST", "/oauth/token", body={"grant_type": "authorization_code", "code": q["code"],
                                                       "redirect_uri": REDIRECT, "client_id": CLIENT["client_id"],
                                                       "code_verifier": v}, form=True)
    return tok


class Mcp:
    def __init__(self, cl, token):
        self.cl, self.token, self.n = cl, token, 0

    def rpc(self, method, params=None):
        self.n += 1
        st, h, d = self.cl.json("POST", "/mcp", body={"jsonrpc": "2.0", "id": self.n, "method": method,
                                                      "params": params or {}},
                                headers={"Authorization": f"Bearer {self.token}",
                                         "Accept": "application/json, text/event-stream"})
        return st, d

    def call(self, name, args=None):
        st, d = self.rpc("tools/call", {"name": name, "arguments": args or {}})
        return d.get("result") or d


def main():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    logdir = Path(tempfile.mkdtemp(prefix="edcproto_"))
    app = server.App(port, log_dir=logdir)
    srv = app.serve()
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    cl = Client(port)
    secrets_seen = []

    # 1. メタデータと 401
    st, _, prm = cl.json("GET", "/.well-known/oauth-protected-resource")
    check("保護リソースのメタデータ（RFC 9728）", st == 200 and prm["resource"] == app.oauth.resource
          and prm["authorization_servers"] == [app.issuer])
    st, _, asm = cl.json("GET", "/.well-known/oauth-authorization-server")
    check("認可サーバのメタデータ（RFC 8414）: S256 のみ・DCR なし",
          st == 200 and asm["code_challenge_methods_supported"] == ["S256"] and "registration_endpoint" not in asm
          and asm["token_endpoint_auth_methods_supported"] == ["none"])
    st, h, _ = cl.req("POST", "/mcp", body={"jsonrpc": "2.0", "id": 1, "method": "initialize"})
    check("トークンなしの /mcp は 401 と resource_metadata", st == 401
          and 'resource_metadata="' + app.issuer + '/.well-known/oauth-protected-resource"' in h.get("WWW-Authenticate", ""))
    st, _, _ = cl.req("GET", "/.well-known/oauth-authorization-server", headers={"Host": "evil.example:80"})
    check("Host が自分以外なら 403（DNS リバインディング対策）", st == 403)

    # 2. 認可要求の拒否
    _, c = pkce()
    st, h, _ = cl.req("GET", authorize_qs(c, client_id="unknown-client"))
    check("未登録のクライアント: 画面でエラー（リダイレクトしない）", st == 400 and "Location" not in h)
    st, h, _ = cl.req("GET", authorize_qs(c, redirect_uri="http://127.0.0.1:53682/callback"))
    check("リダイレクト URI 不一致（127.0.0.1）: 画面でエラー", st == 400 and "Location" not in h)
    st, h, _ = cl.req("GET", authorize_qs(None, code_challenge_method=None))
    q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.get("Location", "")).query))
    check("PKCE なし: invalid_request で戻す（state 付き）", st == 302 and q.get("error") == "invalid_request"
          and q.get("state") == "st-123")
    st, h, _ = cl.req("GET", authorize_qs(c, code_challenge_method="plain"))
    q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.get("Location", "")).query))
    check("PKCE plain: invalid_request", q.get("error") == "invalid_request")
    st, h, _ = cl.req("GET", authorize_qs(c, scope="edc.read edc.superuser"))
    q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.get("Location", "")).query))
    check("不明なスコープ: invalid_scope", q.get("error") == "invalid_scope")

    # 3. 認可コード＋PKCE
    _, c = pkce()
    st, h, _ = cl.req("GET", authorize_qs(c))
    check("ログイン画面の CSP: form-action に登録済みリダイレクト先のオリジンを含む",
          "form-action 'self' http://localhost:53682" in h.get("Content-Security-Policy", ""),
          h.get("Content-Security-Policy"))
    v, c = pkce()
    st, q, d = login(cl, password="wrong-password", challenge=c)
    check("パスワード誤り: ログイン画面に戻る", st == 200 and "パスワードが違います" in d.decode())
    v, c = pkce()
    st, q, _ = login(cl, challenge=c)
    check("ログイン成功: code・state・iss 付きでリダイレクト", st == 302 and q.get("code") and q.get("state") == "st-123"
          and q.get("iss") == app.issuer)
    tok_req = {"grant_type": "authorization_code", "code": q["code"], "redirect_uri": REDIRECT,
               "client_id": CLIENT["client_id"]}
    st, _, r = cl.json("POST", "/oauth/token", body={**tok_req, "code_verifier": pkce()[0]}, form=True)
    check("code_verifier 誤り: invalid_grant", st == 400 and r["error"] == "invalid_grant")
    st, _, r = cl.json("POST", "/oauth/token", body={**tok_req, "code_verifier": v}, form=True)
    check("一度失敗した認可コードは使えない", st == 400 and r["error"] == "invalid_grant")

    v, c = pkce()
    _, q, _ = login(cl, challenge=c)
    tok_req["code"] = q["code"]
    st, _, r = cl.json("POST", "/oauth/token", body=tok_req, form=True)
    check("code_verifier なし: invalid_request", st == 400 and r["error"] == "invalid_request")

    v, c = pkce()
    _, q, _ = login(cl, challenge=c)
    tok_req["code"] = q["code"]
    st, h, tok = cl.json("POST", "/oauth/token", body={**tok_req, "code_verifier": v}, form=True)
    check("正しい code_verifier: トークン発行（no-store）", st == 200 and tok["token_type"] == "Bearer"
          and h.get("Cache-Control") == "no-store")
    secrets_seen += [tok["access_token"], tok["refresh_token"], q["code"]]
    m = Mcp(cl, tok["access_token"])
    st, _ = m.rpc("ping")
    check("発行したトークンで /mcp を呼べる", st == 200)
    st, _, r = cl.json("POST", "/oauth/token", body={**tok_req, "code_verifier": v}, form=True)
    st2, _ = m.rpc("ping")
    check("認可コードの再利用: 拒否し、発行済みトークンも失効", st == 400 and st2 == 401)

    tok = get_token(cl)
    secrets_seen += [tok["access_token"], tok["refresh_token"]]
    rf = {"grant_type": "refresh_token", "refresh_token": tok["refresh_token"], "client_id": CLIENT["client_id"]}
    st, _, tok2 = cl.json("POST", "/oauth/token", body=rf, form=True)
    st_again, _, _ = cl.json("POST", "/oauth/token", body=rf, form=True)
    check("リフレッシュトークンの回転: 新しい組を発行し、古いものは 1 回限り", st == 200 and st_again == 400)
    secrets_seen += [tok2["access_token"], tok2["refresh_token"]]

    # 4. MCP
    m = Mcp(cl, tok2["access_token"])
    st, d = m.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                 "clientInfo": {"name": "test", "version": "0"}})
    check("initialize: クライアントの版を返す", d["result"]["protocolVersion"] == "2025-06-18")
    st, _, _ = cl.req("POST", "/mcp", body={"jsonrpc": "2.0", "method": "notifications/initialized"},
                      headers={"Authorization": f"Bearer {tok2['access_token']}"})
    check("通知には 202", st == 202)
    st, d = m.rpc("tools/list")
    names = {t["name"] for t in d["result"]["tools"]}
    dm_perms = set(FX["roles"]["DM"])
    expected = {n for n, p in server.POLICY.items() if p["permission"] is None or p["permission"] in dm_perms}
    check(f"tools/list: DM のロールで使える {len(expected)} ツール（施設・ユーザー管理の 5 ツールは出ない）",
          names == expected and len(server.TOOLS) == 32 and "site_plan" not in names, str(sorted(names ^ expected)))
    who = m.call("whoami")
    check("whoami", who["structuredContent"]["user"]["login"] == "dm.test" and who["structuredContent"]["env"] == "uat")
    check("request_id の形式（req_ + ULID）", re.fullmatch(r"req_[0-9A-Z]{26}", who["structuredContent"]["request_id"]))
    sl = m.call("study_list")["structuredContent"]
    check("study_list: 権限のある試験だけ（REG-001 は出ない）", [i["study"] for i in sl["items"]] == ["EX-001"])

    r = m.call("subject_list", {"study": "EX-001"})
    check("subject_list: 絞り込みなしは FILTER_REQUIRED", r["isError"] and r["structuredContent"]["error"]["code"] == "FILTER_REQUIRED")
    r = m.call("subject_list", {"study": "EX-001", "site": "S01"})["structuredContent"]
    basis = {i["subject"]: i["day_basis"] for i in r["items"]}
    check("subject_list S01: 起点の種類（割付済み = reference、脱落 = fallback）",
          basis == {"S01-001": "reference", "S01-002": "fallback"}, str(basis))
    r = m.call("subject_list", {"study": "EX-001", "status": "screening"})["structuredContent"]
    check("subject_list 状態で絞り込み: 起点なし = none", [(i["subject"], i["day_basis"]) for i in r["items"]]
          == [("S02-001", "none")])
    r = m.call("subject_list", {"study": "EX-001", "site": "S01", "page_size": 1})["structuredContent"]
    r2 = m.call("subject_list", {"study": "EX-001", "site": "S01", "page_size": 1, "cursor": r["next_cursor"]})
    check("ページング: next_cursor で次のページ", r["next_cursor"] and r2["structuredContent"]["items"][0]["subject"] == "S01-002")
    r3 = m.call("subject_list", {"study": "EX-001", "site": "S02", "page_size": 1, "cursor": r["next_cursor"]})
    check("ページング: 条件の違う cursor は INVALID_INPUT", r3["isError"] and r3["structuredContent"]["error"]["code"] == "INVALID_INPUT")

    # 5. AI ビュー
    fd = m.call("form_data_get", {"study": "EX-001", "subject": "S01-001"})
    text = json.dumps(fd, ensure_ascii=False)
    check("form_data_get: 応答のどこにも実日付がない", not REAL_DATE.search(text), REAL_DATE.search(text) and REAL_DATE.search(text).group(0))
    rec = {(i["event"], i["form"]): i for i in fd["structuredContent"]["items"]}
    check("起点前の日付（同意日 2027-03-30、割付日 2027-04-12）= Day -13", rec[("SCR", "IC")]["values"]["DSSTDAT"] == {"dy": -13})
    check("生年月日（identifiable）は masked", rec[("SCR", "DM")]["values"]["BRTHDAT"] == {"masked": True, "reason": "identifiable"})
    ae = rec[("LOG", "AE")]["rows"]["AE_MAIN"]
    check("AE 発現日 2027-04-20 = Day 9", ae[0]["AESTDAT"] == {"dy": 9})
    check("部分日付 2027-05 = Day 20〜50（month）", ae[1]["AESTDAT"] == {"dy_min": 20, "dy_max": 50, "precision": "month"}, str(ae[1]["AESTDAT"]))
    check("AE 名（pass）の日付・電話番号は伏せ字", "[日付]" in ae[1]["AETERM"] and "[電話]" in ae[1]["AETERM"]
          and "03-1234" not in ae[1]["AETERM"], ae[1]["AETERM"])
    check("選択肢はコードと表示名", ae[0]["AETOXGR"] == {"code": 1, "decode": "Grade 1"})
    check("未入力は null", rec[("W4", "VS")]["values"]["PULSE"] is None)
    check("未解決クエリ（行つき）", {"item": "AESTDAT", "row": 2, "query_id": "qry_00000000000000000000000002"} in rec[("LOG", "AE")]["open_queries"])
    fd = m.call("form_data_get", {"study": "EX-001", "subject": "S02-001"})["structuredContent"]
    check("起点のない症例: 日付は no_anchor で masked、day_basis = none",
          fd["day_basis"] == "none" and fd["items"][0]["values"]["BRTHDAT"]["masked"] is True)
    fd = m.call("form_data_get", {"study": "EX-001", "subject": "S01-002", "forms": ["IE"]})["structuredContent"]
    check("フォームで絞り込み・繰り返し行", [i["form"] for i in fd["items"]] == ["IE"]
          and fd["items"][0]["rows"]["IE_UNMET"][0]["IETESTCD"]["code"] == "IN02")

    # 6. 権限
    r = m.call("subject_list", {"study": "REG-001", "site": "S01"})
    check("権限のない試験: NOT_FOUND", r["isError"] and r["structuredContent"]["error"]["code"] == "NOT_FOUND")
    r = m.call("study_get", {"study": "EX-001"})
    check("未実装ツール: NOT_IMPLEMENTED", r["isError"] and r["structuredContent"]["error"]["code"] == "NOT_IMPLEMENTED")
    r = m.call("whoami", {"unexpected": 1})
    check("知らない引数: INVALID_INPUT", r["isError"] and r["structuredContent"]["error"]["code"] == "INVALID_INPUT")
    st, d = m.rpc("tools/call", {"name": "no_such_tool", "arguments": {}})
    check("存在しないツール: JSON-RPC エラー -32602", d.get("error", {}).get("code") == -32602)
    mt = get_token(cl, "monitor.test")
    secrets_seen += [mt["access_token"], mt["refresh_token"]]
    check("モニター: 認可されたスコープは edc.read と edc.query だけ", set(mt["scope"].split()) == {"edc.read", "edc.query"})
    mm = Mcp(cl, mt["access_token"])
    st, d = mm.rpc("tools/list")
    mnames = {t["name"] for t in d["result"]["tools"]}
    check("モニター: tools/list に臨床データ・構築系が出ない",
          "subject_list" not in mnames and "spec_apply" not in mnames and "whoami" in mnames, str(sorted(mnames)))
    st, d = mm.rpc("tools/call", {"name": "form_data_get", "arguments": {"study": "EX-001", "subject": "S01-001"}})
    check("モニター: 見えないツールの呼び出しは拒否", d.get("error", {}).get("code") == -32602)

    # 7. ログ
    logs = "".join(p.read_text(encoding="utf-8") for p in logdir.glob("*.jsonl"))
    leaked = [s for s in secrets_seen if s in logs] + [p for p in PW.values() if p in logs]
    check("ログにトークン・認可コード・パスワードが残らない", not leaked)
    acc = [json.loads(x) for x in (logdir / "access.jsonl").read_text(encoding="utf-8").splitlines()]
    check("アクセスログ: form_data_get の対象症例を記録", any(a["tool"] == "form_data_get" and a["returned"]["subjects"] == ["S01-001"] for a in acc))
    oauth = [json.loads(x) for x in (logdir / "oauth.jsonl").read_text(encoding="utf-8").splitlines()]
    check("OAuth ログ: PKCE の成否を記録", any(o.get("pkce") == "S256 ok" for o in oauth))

    srv.shutdown()
    print(f"\n結果: {'すべて合格' if not fails else f'不合格 {fails} 件'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
