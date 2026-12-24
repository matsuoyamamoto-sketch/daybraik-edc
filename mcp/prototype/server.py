"""DaybrAIk の MCP サーバの試作（Python 標準ライブラリ＋pyyaml・jsonschema）

  python mcp/prototype/server.py [--port 8765]

目的（基本設計書 8 章、12 章の決定事項 9。2026-12-02 に Claude Code 2.1.334 で確認済み）:
  1. Claude Code が、事前登録の公開クライアント＋PKCE（S256）で EDC の OAuth にログインできるか
  2. 保護リソースのメタデータ（RFC 9728）と認可サーバのメタデータ（RFC 8414）で認可サーバを見つけられるか
  3. generated/tools.uat.json を tools/list でそのまま返し、Claude Code が受け付けるか
  4. 読み取り 4 ツール（whoami / study_list / subject_list / form_data_get）が outputSchema どおりに返り、
     臨床データが AI ビュー変換（ai_view.py。実日付を返さない）を通るか

本番ではない。Rails（Doorkeeper＋mcp gem）の実装前に、プロトコルの挙動を確かめるためのもの。
  - データは fixtures.yaml の架空データ。多要素認証・データベース・監査証跡は省略
  - トークンはメモリ上（再起動で失効）。ログは mcp/prototype/.local/ に書く（トークンの値は書かない）
  - 127.0.0.1 だけで待ち受ける
"""
from __future__ import annotations

import argparse
import base64
import datetime as dt
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import sys
import threading
import time
import urllib.parse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import jsonschema
import yaml

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "spec" / "tools"))
sys.path.insert(0, str(ROOT / "mcp" / "tools"))
import ai_view  # noqa: E402
from specio import index, load_spec  # noqa: E402

SERVER_VERSION = "prototype-0.1"
PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26"]   # 先頭が最新
CODE_TTL = 60            # 認可コードの有効期限（秒）
ACCESS_TTL = 15 * 60     # アクセストークン（秒）
REFRESH_TTL = 8 * 3600   # リフレッシュトークン（秒）
PENDING_TTL = 10 * 60    # ログイン画面の有効期限（秒）
LOCK_AFTER = 5           # 連続失敗でロック（URS-SEC-004）
RATE_PER_MIN = 120       # 利用者ごとの呼び出し上限（MCP 設計書 5.1 RATE_LIMITED）
VERIFIER_RE = re.compile(r"^[A-Za-z0-9\-._~]{43,128}$")
CHALLENGE_RE = re.compile(r"^[A-Za-z0-9\-_]{43}$")


# ================================================================ 共通
def now() -> float:
    return time.time()


def utc_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")


_CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def ulid() -> str:
    """ULID（時刻 48 bit＋乱数 80 bit、Crockford base32 で 26 文字）"""
    n = (int(now() * 1000) << 80) | secrets.randbits(80)
    return "".join(_CROCKFORD[(n >> (5 * i)) & 31] for i in reversed(range(26)))


def request_id() -> str:
    return "req_" + ulid()


def b64url(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def s256(verifier: str) -> str:
    return b64url(hashlib.sha256(verifier.encode("ascii")).digest())


def hash_password(pw: str) -> tuple[bytes, bytes]:
    salt = secrets.token_bytes(16)
    return salt, hashlib.pbkdf2_hmac("sha256", pw.encode(), salt, 200_000)


def check_password(pw: str, salt: bytes, digest: bytes) -> bool:
    return hmac.compare_digest(hashlib.pbkdf2_hmac("sha256", pw.encode(), salt, 200_000), digest)


class JsonlLog:
    """1 行 1 件の JSON ログ。トークン・パスワードの値は渡さないこと。"""

    def __init__(self, path: Path):
        self.path, self.lock = path, threading.Lock()
        path.parent.mkdir(parents=True, exist_ok=True)

    def write(self, **rec):
        rec = {"at": utc_iso(), **rec}
        with self.lock, self.path.open("a", encoding="utf-8") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")


class ToolError(Exception):
    """ツールの失敗（MCP の isError: true で返す。MCP 設計書 5.1）"""

    def __init__(self, code: str, message: str, details: dict | None = None):
        super().__init__(message)
        self.code, self.message, self.details = code, message, details or {}


# ================================================================ データ
class Store:
    def __init__(self, fixtures_path: Path):
        fx = yaml.safe_load(fixtures_path.read_text(encoding="utf-8"))
        self.env = fx["env"]
        self.clients = {c["client_id"]: c for c in fx["clients"]}
        self.roles = fx["roles"]
        self.users = {}
        for u in fx["users"]:
            salt, dig = hash_password(u.pop("password"))     # 平文は保持しない
            self.users[u["login"]] = {**u, "salt": salt, "digest": dig, "failed": 0, "locked": False}
        self.studies = {}
        for s in fx["studies"]:
            if s.get("spec"):
                spec = load_spec(str(ROOT / s["spec"]))
                st = spec["study"]
                s.update(spec=spec, ix=index(spec), name=st["name"], blinding=st["blinding"],
                         regulatory_category=st["regulatory_category"],
                         codelists={c["oid"]: c for c in spec["codelists"]})
            self.studies[s["study"]] = s
        self.validate()

    def validate(self):
        """架空データが試験定義と合っているか（項目・グループ・コード）。合わなければ起動しない。"""
        errs = []
        for s in self.studies.values():
            ix = s.get("ix")
            for subj in s.get("subjects", []):
                for rec in subj.get("records", []):
                    f = rec["form"]
                    if not ix or f not in ix["forms"]:
                        errs.append(f"{subj['subject']}: フォーム {f} がない")
                        continue
                    groups = {g["oid"]: g for g in ix["forms"][f]["item_groups"]}
                    pairs = [(k, v, None) for k, v in rec.get("values", {}).items()]
                    for g, rows in rec.get("rows", {}).items():
                        if g not in groups or not groups[g].get("repeating"):
                            errs.append(f"{subj['subject']}: {f}.{g} は繰り返しグループではない")
                        pairs += [(k, v, g) for r in rows for k, v in r.items()]
                    for k, v, g in pairs:
                        hit = ix["items"].get(f"{f}.{k}")
                        if not hit:
                            errs.append(f"{subj['subject']}: 項目 {f}.{k} がない")
                            continue
                        _, grp, it = hit
                        if bool(grp.get("repeating")) != (g is not None):
                            errs.append(f"{subj['subject']}: {f}.{k} の置き場所（values / rows）が違う")
                        if it.get("codelist") and v is not None:
                            codes = {str(c["code"]) for c in s["codelists"][it["codelist"]]["items"]}
                            if str(v) not in codes:
                                errs.append(f"{subj['subject']}: {f}.{k} のコード {v} が {it['codelist']} にない")
        if errs:
            raise SystemExit("fixtures.yaml の誤り:\n  " + "\n  ".join(errs))

    def permissions(self, user: dict, study: str) -> set[str]:
        return {p for r in user["roles"].get(study, []) for p in self.roles[r]}


# ================================================================ OAuth 2.1（認可サーバ）
class OAuth:
    def __init__(self, store: Store, issuer: str, resource: str, log: JsonlLog):
        self.store, self.issuer, self.resource, self.log = store, issuer, resource, log
        self.lock = threading.Lock()
        self.pending, self.codes, self.access, self.refresh = {}, {}, {}, {}

    # ---- メタデータ
    def protected_resource_metadata(self) -> dict:
        return {"resource": self.resource, "authorization_servers": [self.issuer],
                "scopes_supported": sorted(SCOPES), "bearer_methods_supported": ["header"],
                "resource_name": "EDC（試作・UAT）"}

    def server_metadata(self) -> dict:
        # registration_endpoint は載せない（動的クライアント登録は提供しない。基本設計書 8 章）
        return {"issuer": self.issuer,
                "authorization_endpoint": f"{self.issuer}/oauth/authorize",
                "token_endpoint": f"{self.issuer}/oauth/token",
                "response_types_supported": ["code"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"],
                "token_endpoint_auth_methods_supported": ["none"],
                "scopes_supported": sorted(SCOPES),
                "authorization_response_iss_parameter_supported": True}

    # ---- 認可エンドポイント
    def authorize_request(self, q: dict) -> tuple[str, dict]:
        """戻り値: ("page", {...}) ログイン画面 / ("redirect", {url}) / ("error_page", {message})"""
        cid, ruri, state = q.get("client_id"), q.get("redirect_uri"), q.get("state")
        rec = dict(endpoint="authorize", client_id=cid, redirect_uri=ruri,
                   code_challenge=bool(q.get("code_challenge")),
                   code_challenge_method=q.get("code_challenge_method"),
                   scope=q.get("scope"), resource=q.get("resource"))
        client = self.store.clients.get(cid)
        if not client:
            self.log.write(**rec, result="unknown_client")
            return "error_page", {"message": f"登録されていないクライアントです（client_id: {cid}）。"
                                             "Claude Code の .mcp.json の oauth.clientId を確認してください。"}
        if ruri not in client["redirect_uris"]:
            # リダイレクト先が不正なときは、そこへ戻さずに画面でエラーを出す（RFC 6749 4.1.2.1）
            self.log.write(**rec, result="redirect_uri_mismatch")
            return "error_page", {"message": f"リダイレクト URI が登録と一致しません（{ruri}）。"
                                             f"登録: {', '.join(client['redirect_uris'])}"}

        def err(code, desc):
            self.log.write(**rec, result=code, detail=desc)
            p = {"error": code, "error_description": desc, "iss": self.issuer}
            if state:
                p["state"] = state
            return "redirect", {"url": ruri + "?" + urllib.parse.urlencode(p)}

        if q.get("response_type") != "code":
            return err("unsupported_response_type", "response_type は code だけです")
        if not q.get("code_challenge") or q.get("code_challenge_method") != "S256":
            return err("invalid_request", "PKCE（code_challenge と code_challenge_method=S256）が必要です")
        if not CHALLENGE_RE.match(q["code_challenge"]):
            return err("invalid_request", "code_challenge の形式が正しくありません")
        scopes = (q.get("scope") or " ".join(sorted(SCOPES))).split()
        if not set(scopes) <= SCOPES:
            return err("invalid_scope", f"不明なスコープ: {' '.join(sorted(set(scopes) - SCOPES))}")
        if q.get("resource") and q["resource"].rstrip("/") != self.resource:
            return err("invalid_target", f"resource が一致しません（{q['resource']}）")
        rid = secrets.token_urlsafe(24)
        with self.lock:
            self.pending[rid] = {"client_id": cid, "redirect_uri": ruri, "state": state,
                                 "challenge": q["code_challenge"], "scopes": scopes,
                                 "resource": self.resource, "exp": now() + PENDING_TTL}
        self.log.write(**rec, result="login_page")
        return "page", {"rid": rid, "client": client, "scopes": scopes}

    def authorize_submit(self, form: dict) -> tuple[str, dict]:
        with self.lock:
            p = self.pending.get(form.get("rid", ""))
        if not p or p["exp"] < now():
            return "error_page", {"message": "ログイン画面の有効期限が切れました。Claude Code からやり直してください。"}

        def back(params):
            params = {**params, "iss": self.issuer}
            if p["state"]:
                params["state"] = p["state"]
            with self.lock:
                self.pending.pop(form["rid"], None)
            return "redirect", {"url": p["redirect_uri"] + "?" + urllib.parse.urlencode(params)}

        if form.get("action") != "allow":
            self.log.write(endpoint="authorize_submit", client_id=p["client_id"], result="access_denied")
            return back({"error": "access_denied", "error_description": "利用者が拒否しました"})
        user = self.store.users.get(form.get("login", ""))
        if not user or user["locked"] or not check_password(form.get("password", ""), user["salt"], user["digest"]):
            if user and not user["locked"]:
                user["failed"] += 1
                if user["failed"] >= LOCK_AFTER:
                    user["locked"] = True
            self.log.write(endpoint="authorize_submit", client_id=p["client_id"], login=form.get("login"),
                           result="locked" if user and user["locked"] else "bad_credentials")
            msg = "アカウントがロックされています。" if user and user["locked"] else "ログイン ID 又はパスワードが違います。"
            client = self.store.clients[p["client_id"]]
            return "page", {"rid": form["rid"], "client": client, "scopes": p["scopes"], "error": msg}
        user["failed"] = 0
        granted = [s for s in p["scopes"] if s in user["scopes"]]
        if not granted:
            return back({"error": "access_denied", "error_description": "許可できるスコープがありません"})
        code = secrets.token_urlsafe(32)
        with self.lock:
            self.codes[code] = {**p, "login": user["login"], "scopes": granted, "exp": now() + CODE_TTL,
                                "used": False, "tokens": []}
        self.log.write(endpoint="authorize_submit", client_id=p["client_id"], login=user["login"],
                       scopes=granted, result="code_issued")
        return back({"code": code})

    # ---- トークンエンドポイント
    def token(self, form: dict) -> tuple[int, dict]:
        gt = form.get("grant_type")
        rec = dict(endpoint="token", grant_type=gt, client_id=form.get("client_id"),
                   code_verifier=bool(form.get("code_verifier")))

        def fail(code, desc, status=400):
            self.log.write(**rec, result=code, detail=desc)
            return status, {"error": code, "error_description": desc}

        if form.get("client_id") not in self.store.clients:
            return fail("invalid_client", "登録されていないクライアントです", 401)
        if gt == "authorization_code":
            with self.lock:
                c = self.codes.get(form.get("code", ""))
                if c and c["used"]:
                    # 認可コードの再利用: そのコードで発行したトークンを失効させる（OAuth 2.1 4.1.3）
                    for t in c["tokens"]:
                        self.access.pop(t, None)
                        self.refresh.pop(t, None)
                    c["tokens"] = []
                    replay = True
                else:
                    replay = False
                    if c:
                        c["used"] = True      # 成否にかかわらず 1 回限り
            if replay:
                return fail("invalid_grant", "認可コードは使用済みです（発行済みのトークンを失効させました）")
            if not c or c["exp"] < now():
                return fail("invalid_grant", "認可コードがない又は期限切れです")
            if c["client_id"] != form.get("client_id") or c["redirect_uri"] != form.get("redirect_uri"):
                return fail("invalid_grant", "client_id 又は redirect_uri が認可要求と一致しません")
            v = form.get("code_verifier", "")
            if not VERIFIER_RE.match(v):
                return fail("invalid_request", "code_verifier がない又は形式が正しくありません（PKCE）")
            if not hmac.compare_digest(s256(v), c["challenge"]):
                return fail("invalid_grant", "code_verifier が code_challenge と一致しません（PKCE）")
            body = self._issue(c["login"], c["client_id"], c["scopes"], c["resource"], c)
            self.log.write(**rec, login=c["login"], pkce="S256 ok", result="token_issued")
            return 200, body
        if gt == "refresh_token":
            with self.lock:
                r = self.refresh.pop(form.get("refresh_token", ""), None)   # 回転（1 回限り）
            if not r or r["exp"] < now() or r["client_id"] != form.get("client_id"):
                return fail("invalid_grant", "リフレッシュトークンがない・期限切れ・使用済みです")
            scopes = form.get("scope", "").split() or r["scopes"]
            if not set(scopes) <= set(r["scopes"]):
                return fail("invalid_scope", "元のスコープを超えています")
            body = self._issue(r["login"], r["client_id"], scopes, r["resource"], None)
            self.log.write(**rec, login=r["login"], result="token_refreshed")
            return 200, body
        return fail("unsupported_grant_type", f"grant_type {gt} は使えません")

    def _issue(self, login, client_id, scopes, resource, code_rec):
        at, rt = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
        base = {"login": login, "client_id": client_id, "scopes": scopes, "resource": resource}
        with self.lock:
            self.access[at] = {**base, "exp": now() + ACCESS_TTL}
            self.refresh[rt] = {**base, "exp": now() + REFRESH_TTL}
            if code_rec is not None:
                code_rec["tokens"] += [at, rt]
        return {"access_token": at, "token_type": "Bearer", "expires_in": ACCESS_TTL,
                "refresh_token": rt, "scope": " ".join(scopes)}

    def check_bearer(self, header: str | None):
        if not header or not header.startswith("Bearer "):
            return None, "missing"
        with self.lock:
            t = self.access.get(header[7:].strip())
        if not t or t["exp"] < now():
            return None, "invalid"
        if t["resource"] != self.resource:
            return None, "invalid"
        return t, None


# ================================================================ MCP ツール
TOOLS_FILE = ROOT / "mcp" / "schema" / "generated" / "tools.uat.json"
POLICY_FILE = ROOT / "mcp" / "schema" / "generated" / "policy.json"
TOOLS = {t["name"]: t for t in json.loads(TOOLS_FILE.read_text(encoding="utf-8"))["tools"]}
POLICY = json.loads(POLICY_FILE.read_text(encoding="utf-8"))["tools"]
SCOPES = {p["scope"] for p in POLICY.values()}
IMPLEMENTED = {"whoami", "study_list", "subject_list", "form_data_get"}


class Tools:
    def __init__(self, store: Store, access_log: JsonlLog):
        self.store, self.access_log = store, access_log
        self.validators = {n: jsonschema.Draft202012Validator(t["inputSchema"]) for n, t in TOOLS.items()}
        self.out_validators = {n: jsonschema.Draft202012Validator(t["outputSchema"])
                               for n, t in TOOLS.items() if "outputSchema" in t}
        self.calls, self.calls_lock = {}, threading.Lock()

    # ---- 一覧（権限で絞る）
    def visible(self, user, scopes) -> list[dict]:
        out = []
        for name, t in TOOLS.items():
            pol = POLICY[name]
            if pol["envs"].get(self.store.env, "none") == "none" or pol["scope"] not in scopes:
                continue
            if pol["permission"] and not any(pol["permission"] in self.store.permissions(user, s)
                                             for s in user["roles"]):
                continue
            out.append(t)
        return out

    # ---- 呼び出し
    def call(self, name, args, token) -> tuple[dict, bool]:
        rid = request_id()
        user = self.store.users[token["login"]]
        try:
            self.rate_limit(user["login"])
            pol = POLICY[name]
            if pol["scope"] not in token["scopes"]:
                raise ToolError("SCOPE_REQUIRED", f"このツールにはスコープ {pol['scope']} が必要です。"
                                                  "Claude Code の /mcp から再ログインしてください。")
            if pol.get("filter_required") and name == "subject_list" and not ({"site", "status"} & set(args)):
                raise ToolError("FILTER_REQUIRED", "施設（site）か状態（status）を指定してください。")
            errors = sorted(self.validators[name].iter_errors(args), key=lambda e: list(e.path))
            if errors:
                raise ToolError("INVALID_INPUT", "入力がスキーマに合いません。",
                                {"errors": [{"path": "/".join(map(str, e.path)) or "(root)", "message": e.message}
                                            for e in errors[:10]]})
            if name not in IMPLEMENTED:
                raise ToolError("NOT_IMPLEMENTED", f"{name} は試作では未実装です（whoami・study_list・"
                                                   "subject_list・form_data_get だけ動きます）。")
            study = args.get("study")
            if pol.get("study_scoped") or study:
                s = self.store.studies.get(study)
                if not s or study not in user["roles"]:
                    raise ToolError("NOT_FOUND", f"試験 {study} がない、又は権限がありません。")
                if pol["permission"] and pol["permission"] not in self.store.permissions(user, study):
                    raise ToolError("PERMISSION_DENIED", f"試験 {study} でのロールに権限 {pol['permission']} がありません。")
            result, summary = getattr(self, "t_" + name)(rid, args, user, token)
        except ToolError as e:
            body = {"request_id": rid, "error": {"code": e.code, "message": e.message, "details": e.details}}
            return {"content": [{"type": "text", "text": f"{e.code}: {e.message}"}],
                    "structuredContent": body, "isError": True}, False
        problems = [e.message for e in self.out_validators[name].iter_errors(result)]
        if problems:     # 試作の不具合。定義と実装のずれを見逃さない
            raise RuntimeError(f"{name} の出力が outputSchema に合いません: {problems[:3]}")
        return {"content": [{"type": "text", "text": summary},
                            {"type": "text", "text": json.dumps(result, ensure_ascii=False)}],
                "structuredContent": result, "isError": False}, True

    def rate_limit(self, login):
        t = now()
        with self.calls_lock:
            q = [x for x in self.calls.get(login, []) if x > t - 60]
            if len(q) >= RATE_PER_MIN:
                raise ToolError("RATE_LIMITED", "呼び出しが多すぎます。1 分ほど待ってください。")
            self.calls[login] = q + [t]

    @staticmethod
    def page(items, args, key):
        size = args.get("page_size", 20)
        off = 0
        if args.get("cursor"):
            try:
                c = json.loads(base64.urlsafe_b64decode(args["cursor"] + "=="))
                off, k = int(c["o"]), c["k"]
            except Exception:
                raise ToolError("INVALID_INPUT", "cursor が正しくありません。")
            if k != key:
                raise ToolError("INVALID_INPUT", "cursor は同じ条件の前回の応答のものを渡してください。")
        nxt = None
        if off + size < len(items):
            nxt = base64.urlsafe_b64encode(json.dumps({"o": off + size, "k": key}).encode()).decode().rstrip("=")
        return items[off:off + size], nxt

    # ---- A. 共通
    def t_whoami(self, rid, args, user, token):
        r = {"request_id": rid, "env": self.store.env, "user": {"login": user["login"], "name": user["name"]},
             "scopes": sorted(token["scopes"]), "server_version": SERVER_VERSION}
        return r, f"接続先: {self.store.env}（試作） / 利用者: {user['name']}（{user['login']}）"

    def t_study_list(self, rid, args, user, token):
        rows = []
        for s in self.store.studies.values():
            if "study.read" not in self.store.permissions(user, s["study"]):
                continue
            if args.get("status") and s["status"] != args["status"]:
                continue
            if args.get("regulatory_category") and s["regulatory_category"] != args["regulatory_category"]:
                continue
            name = s["name"] if isinstance(s["name"], dict) else {"ja": s["name"]}
            rows.append({"study": s["study"], "name": name, "regulatory_category": s["regulatory_category"],
                         "blinding": s["blinding"], "status": s["status"], "my_roles": user["roles"][s["study"]]})
        key = hashlib.sha256(json.dumps([args.get("status"), args.get("regulatory_category")]).encode()).hexdigest()[:12]
        items, nxt = self.page(rows, {**args, "page_size": args.get("page_size", 50)}, key)
        return {"request_id": rid, "total": len(rows), "next_cursor": nxt, "items": items}, f"試験 {len(rows)} 件"

    # ---- F. 臨床データ（AI ビュー）
    def anchor_of(self, s, subj):
        """症例の起点（Day 1）。values に SYS.* と起点の項目（FORM.ITEM）の値を集める。"""
        study_ai = s["spec"]["study"].get("ai", {})
        values = dict(subj.get("sys", {}))
        for key in (study_ai.get("reference_date"), study_ai.get("reference_fallback")):
            if key and not key.startswith("SYS."):
                form, item = key.split(".")
                for rec in subj.get("records", []):
                    if rec["form"] == form and rec.get("values", {}).get(item):
                        values[key] = rec["values"][item]
                        break
        return ai_view.resolve_anchor(study_ai, bool(s["spec"].get("randomization")), values)

    def t_subject_list(self, rid, args, user, token):
        s = self.store.studies[args["study"]]
        rows = []
        for subj in s["subjects"]:
            if args.get("site") and subj["site"] != args["site"]:
                continue
            if args.get("status") and subj["status"] != args["status"]:
                continue
            _, basis = self.anchor_of(s, subj)
            recs = subj.get("records", [])
            seen_events = {r["event"] for r in recs}
            expected = sum(len(s["ix"]["events"][e]["forms"]) for e in seen_events if e != "LOG")
            entered = len([r for r in recs if r["event"] != "LOG"])
            row = {"subject": subj["subject"], "site": subj["site"], "status": subj["status"], "day_basis": basis,
                   "forms_entered": len(recs), "forms_missing": max(0, expected - entered),
                   "open_queries": len(subj.get("queries", [])), "lock": subj.get("lock", "none"),
                   "signed": subj.get("signed", False),
                   "forms_unsigned": len([r for r in recs if r.get("status") == "complete" and not r.get("signed")]),
                   "forms_sdv_pending": len([r for r in recs if r.get("sdv") == "pending"])}
            sched = [r for r in recs if r["event"] != "LOG"]
            if sched:
                row["last_event"] = {"event": sched[-1]["event"], "repeat": sched[-1].get("repeat", 1)}
            rows.append(row)
        key = hashlib.sha256(json.dumps([args["study"], args.get("site"), args.get("status")]).encode()).hexdigest()[:12]
        items, nxt = self.page(rows, args, key)
        self.access_log.write(request_id=rid, login=user["login"], channel="mcp", tool="subject_list",
                              study=args["study"], filters={k: args[k] for k in ("site", "status") if k in args},
                              returned={"subjects": [r["subject"] for r in items]})
        return {"request_id": rid, "total": len(rows), "next_cursor": nxt, "items": items}, \
            f"症例 {len(rows)} 件（このページ {len(items)} 件）"

    def t_form_data_get(self, rid, args, user, token):
        s = self.store.studies[args["study"]]
        subj = next((x for x in s["subjects"] if x["subject"] == args["subject"]), None)
        if not subj:
            raise ToolError("NOT_FOUND", f"症例 {args['subject']} がありません。")
        anchor, basis = self.anchor_of(s, subj)
        ix, cls = s["ix"], s["codelists"]

        def conv(form, item, v):
            return ai_view.to_ai(v, ix["items"][f"{form}.{item}"][2], cls, anchor)

        out = []
        for rec in subj.get("records", []):
            if args.get("forms") and rec["form"] not in args["forms"]:
                continue
            if args.get("events") and rec["event"] not in args["events"]:
                continue
            f = rec["form"]
            item = {"event": rec["event"], "repeat": rec.get("repeat", 1), "form": f,
                    "status": rec.get("status", "in_progress"), "lock": rec.get("lock", "none"),
                    "signed": rec.get("signed", False), "sdv": rec.get("sdv", "not_required"),
                    "values": {k: conv(f, k, v) for k, v in rec.get("values", {}).items()}}
            if rec.get("rows"):
                item["rows"] = {g: [{k: conv(f, k, v) for k, v in r.items()} for r in rows]
                                for g, rows in rec["rows"].items()}
            qs = [{"item": q["item"], "query_id": q["query_id"], **({"row": q["row"]} if "row" in q else {})}
                  for q in subj.get("queries", []) if q["event"] == rec["event"] and q["form"] == f]
            if qs:
                item["open_queries"] = qs
            out.append(item)
        key = hashlib.sha256(json.dumps([args["study"], args["subject"], args.get("forms"), args.get("events")])
                             .encode()).hexdigest()[:12]
        items, nxt = self.page(out, args, key)
        self.access_log.write(request_id=rid, login=user["login"], channel="mcp", tool="form_data_get",
                              study=args["study"], filters={k: args[k] for k in ("forms", "events") if k in args},
                              returned={"subjects": [subj["subject"]],
                                        "forms": [f"{i['event']}/{i['form']}" for i in items]})
        return {"request_id": rid, "subject": subj["subject"], "day_basis": basis, "next_cursor": nxt,
                "items": items}, f"症例 {subj['subject']} のフォーム {len(out)} 件（このページ {len(items)} 件、起点: {basis}）"


# ================================================================ HTTP
LOGIN_PAGE = """<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>EDC ログイン（試作）</title>
<style>body{{font-family:"Yu Gothic UI",Meiryo,sans-serif;max-width:460px;margin:40px auto;color:#222}}
.box{{border:1px solid #bbb;border-radius:6px;padding:20px 24px}} h1{{font-size:18px}} label{{display:block;margin:12px 0 4px}}
input[type=text],input[type=password]{{width:100%;padding:6px;box-sizing:border-box}} .env{{background:#fff3cd;padding:4px 8px;font-size:13px}}
.err{{color:#b00020}} ul{{font-size:13px}} button{{margin-top:16px;padding:6px 16px;margin-right:8px}}</style></head><body>
<div class="box"><h1>EDC へのログイン</h1><div class="env">接続先: UAT（試作サーバ。架空データのみ）</div>
<p><b>{client}</b> が、あなたとして EDC に接続することを求めています。</p>
<ul>{scopes}</ul>{error}
<form method="post" action="/oauth/authorize"><input type="hidden" name="rid" value="{rid}">
<label>ログイン ID</label><input type="text" name="login" autocomplete="username" autofocus>
<label>パスワード</label><input type="password" name="password" autocomplete="current-password">
<button name="action" value="allow">ログインして許可</button><button name="action" value="deny">拒否</button>
</form><p style="font-size:12px;color:#666">試作のため多要素認証は省略しています。</p></div></body></html>"""
SCOPE_LABELS = {"edc.read": "試験・定義・施設・ユーザーの読み取り", "edc.build": "試験定義・UAT テストデータ・リリースの計画と適用",
                "edc.admin": "施設・ユーザーの計画と適用", "edc.data": "仮名化した臨床データの読み取り",
                "edc.query": "クエリの読み取りと下書き作成"}


def make_handler(app):
    class Handler(BaseHTTPRequestHandler):
        server_version = "DaybrAIk-Prototype"
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *a):      # 標準エラーに 1 行（クエリ文字列は出さない）
            sys.stderr.write(f"{utc_iso()} {self.command} {self.path.split('?')[0]} {a[1] if len(a) > 1 else ''}\n")

        # ---- 送信
        def send(self, status, body=b"", ctype="application/json", headers=None):
            if isinstance(body, (dict, list)):
                body = json.dumps(body, ensure_ascii=False).encode()
            elif isinstance(body, str):
                body = body.encode()
            self.send_response(status)
            self.send_header("Content-Type", f"{ctype}; charset=utf-8" if body else ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            if body:
                self.wfile.write(body)

        def read_body(self) -> bytes:
            n = int(self.headers.get("Content-Length") or 0)
            if n > 4 * 1024 * 1024:
                raise ValueError("too large")
            return self.rfile.read(n) if n else b""

        def host_ok(self) -> bool:
            """DNS リバインディング対策: Host と Origin を自分自身に限る（MCP の Streamable HTTP の要件）"""
            allowed = {f"127.0.0.1:{app.port}", f"localhost:{app.port}"}
            if self.headers.get("Host") not in allowed:
                return False
            origin = self.headers.get("Origin")
            return origin is None or origin in {f"http://{h}" for h in allowed}

        # ---- GET
        def do_GET(self):
            if not self.host_ok():
                return self.send(403, {"error": "forbidden_host"})
            u = urllib.parse.urlsplit(self.path)
            if u.path in ("/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"):
                return self.send(200, app.oauth.protected_resource_metadata())
            if u.path == "/.well-known/oauth-authorization-server":
                return self.send(200, app.oauth.server_metadata())
            if u.path == "/oauth/authorize":
                q = dict(urllib.parse.parse_qsl(u.query))
                return self.authorize_result(*app.oauth.authorize_request(q))
            if u.path == "/mcp":     # サーバからの SSE ストリームは提供しない
                return self.send(405, {"error": "method_not_allowed"}, headers={"Allow": "POST"})
            return self.send(404, {"error": "not_found"})

        def authorize_result(self, kind, d):
            if kind == "redirect":
                return self.send(302, headers={"Location": d["url"]})
            if kind == "error_page":
                return self.send(400, f'<!doctype html><meta charset="utf-8"><p>{html.escape(d["message"])}</p>',
                                 "text/html")
            scopes = "".join(f"<li>{html.escape(SCOPE_LABELS.get(s, s))}（{s}）</li>" for s in d["scopes"])
            err = f'<p class="err">{html.escape(d["error"])}</p>' if d.get("error") else ""
            page = LOGIN_PAGE.format(client=html.escape(d["client"]["name"]), scopes=scopes, error=err,
                                     rid=html.escape(d["rid"]))
            # form-action は送信後のリダイレクト先にも適用される（Chromium）。'self' だけだと、
            # ログイン後に Claude Code（http://localhost:<port>/callback）へ戻す 302 が止められる。
            # 登録済みのリダイレクト URI のオリジンだけを足す。
            origins = sorted({"{0}://{1}".format(*urllib.parse.urlsplit(u)[:2]) for u in d["client"]["redirect_uris"]})
            csp = f"default-src 'none'; style-src 'unsafe-inline'; form-action 'self' {' '.join(origins)}"
            return self.send(200, page, "text/html", {"X-Frame-Options": "DENY", "Content-Security-Policy": csp})

        # ---- POST
        def do_POST(self):
            if not self.host_ok():
                return self.send(403, {"error": "forbidden_host"})
            path = urllib.parse.urlsplit(self.path).path
            try:
                raw = self.read_body()
            except ValueError:
                return self.send(413, {"error": "too_large"})
            if path == "/oauth/authorize":
                form = dict(urllib.parse.parse_qsl(raw.decode()))
                return self.authorize_result(*app.oauth.authorize_submit(form))
            if path == "/oauth/token":
                form = dict(urllib.parse.parse_qsl(raw.decode()))
                status, body = app.oauth.token(form)
                return self.send(status, body, headers={"Pragma": "no-cache"})
            if path == "/mcp":
                return self.mcp(raw)
            return self.send(404, {"error": "not_found"})

        def do_DELETE(self):
            return self.send(405, {"error": "method_not_allowed"}, headers={"Allow": "POST"})

        # ---- MCP（Streamable HTTP。応答は application/json の 1 件）
        def mcp(self, raw):
            token, why = app.oauth.check_bearer(self.headers.get("Authorization"))
            if not token:
                rm = f'{app.issuer}/.well-known/oauth-protected-resource'
                www = f'Bearer resource_metadata="{rm}"' + (', error="invalid_token"' if why == "invalid" else "")
                return self.send(401, {"error": "unauthorized"}, headers={"WWW-Authenticate": www})
            try:
                msg = json.loads(raw or b"null")
            except json.JSONDecodeError:
                return self.send(400, rpc_error(None, -32700, "Parse error"))
            if not isinstance(msg, dict) or msg.get("jsonrpc") != "2.0":
                return self.send(400, rpc_error(None, -32600, "Invalid Request（バッチは扱いません）"))
            if "method" not in msg or "id" not in msg:       # 通知・クライアントからの応答
                return self.send(202)
            mid, method, params = msg["id"], msg["method"], msg.get("params") or {}
            user = app.store.users[token["login"]]
            app.rpc_log.write(login=token["login"], method=method,
                              tool=params.get("name") if method == "tools/call" else None,
                              protocol_version=self.headers.get("MCP-Protocol-Version"))
            if method == "initialize":
                pv = params.get("protocolVersion")
                return self.send(200, rpc_result(mid, {
                    "protocolVersion": pv if pv in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0],
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": {"name": "daybraik-prototype", "title": "EDC（試作・UAT）", "version": SERVER_VERSION},
                    "instructions": "EDC の試作サーバ（UAT・架空データ）。最初に whoami で接続先を確認する。"
                                    "臨床データの日付は相対日（dy。Day 1 が起点）で返る。実日付は返らない。"}))
            if method == "ping":
                return self.send(200, rpc_result(mid, {}))
            if method == "tools/list":
                return self.send(200, rpc_result(mid, {"tools": app.tools.visible(user, token["scopes"])}))
            if method == "tools/call":
                name, args = params.get("name"), params.get("arguments") or {}
                if name not in TOOLS or not any(t["name"] == name for t in app.tools.visible(user, token["scopes"])):
                    return self.send(200, rpc_error(mid, -32602, f"Unknown tool: {name}"))
                try:
                    result, ok = app.tools.call(name, args, token)
                except Exception as e:      # 試作の不具合
                    sys.stderr.write(f"ERROR {name}: {e}\n")
                    return self.send(200, rpc_error(mid, -32603, f"Internal error: {e}"))
                return self.send(200, rpc_result(mid, result))
            return self.send(200, rpc_error(mid, -32601, f"Method not found: {method}"))

    return Handler


def rpc_result(mid, result):
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def rpc_error(mid, code, message):
    return {"jsonrpc": "2.0", "id": mid, "error": {"code": code, "message": message}}


class App:
    def __init__(self, port: int, fixtures: Path = HERE / "fixtures.yaml", log_dir: Path = HERE / ".local"):
        self.port = port
        self.issuer = f"http://127.0.0.1:{port}"
        self.store = Store(fixtures)
        self.oauth = OAuth(self.store, self.issuer, f"{self.issuer}/mcp", JsonlLog(log_dir / "oauth.jsonl"))
        self.tools = Tools(self.store, JsonlLog(log_dir / "access.jsonl"))
        self.rpc_log = JsonlLog(log_dir / "rpc.jsonl")

    def serve(self) -> ThreadingHTTPServer:
        return ThreadingHTTPServer(("127.0.0.1", self.port), make_handler(self))


def main(argv=None):
    ap = argparse.ArgumentParser(description="DaybrAIk の MCP サーバの試作")
    ap.add_argument("--port", type=int, default=int(os.environ.get("EDC_PROTO_PORT", 8765)))
    a = ap.parse_args(argv)
    app = App(a.port)
    srv = app.serve()
    print(f"DaybrAIk MCP 試作サーバ: {app.issuer}/mcp （Ctrl+C で停止）", flush=True)
    print(f"  ツール {len(TOOLS)} 件（実装済み: {', '.join(sorted(IMPLEMENTED))}）", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()
