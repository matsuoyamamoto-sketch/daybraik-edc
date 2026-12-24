// 「終了とアーカイブ」の画面（DS-13 6 章。段階 16 の 16-1。2026-12-18 のユーザーの決定）: 終了の条件、申請（理由・確かめの窓）、
// 承認（電子署名。コメントは任意）・却下（理由 5 文字以上）・取り下げ、条件が崩れたときの承認の止め、終了した試験の再開とアーカイブの状態。
// 16-2: アーカイブの作成の結果（抽出時点・中身・置き場所・manifest・検証）、作成中の読み直し（5 秒ごと）、失敗の後の作り直し（確かめの窓）
// 16-4: 終了した試験の確定と再開の種類の選択、確定の承認の署名の窓（抽出時点・manifest と表の要約値の SHA-256・満了日）、
// 確定の後の DB からの削除の前提と進み具合（保持期限の記録まで・削除中は読み直す）
import { MantineProvider } from "@mantine/core"
import { ModalsProvider } from "@mantine/modals"
import { Notifications } from "@mantine/notifications"
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { ArchiveInfo, LifecycleEntry, LifecycleProps, PurgeReadiness } from "@/types/lifecycle"

const { post, postJson, reload, pageProps } = vi.hoisted(() => ({
  post: vi.fn(),
  postJson: vi.fn(),
  reload: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { post, reload, on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))
vi.mock("@/lib/http", () => ({ postJson, SERVER_CONTACT_EVENT: "edc:server-contact" }))

import LifecycleIndex from "@/pages/Lifecycle/Index"

const wrap = (node: ReactNode) =>
  render(
    <MantineProvider env="test">
      <ModalsProvider>
        <Notifications />
        {node}
      </ModalsProvider>
    </MantineProvider>,
  )

const NAMES = ["study_active", "study_locked", "no_open_query", "no_pending_query_draft", "no_pending_lock_release",
  "no_pending_change_request", "no_pending_migration", "no_running_check", "exports_settled"]
const allOk = NAMES.map((name) => ({ name, ok: true, count: name.startsWith("no_") || name === "exports_settled" ? 0 : null }))
const urls = { request: "/studies/1/lifecycle", approve: null, reject: null, withdraw: null, locks: "/studies/1/locks", queries: "/studies/1/queries" }
const props = (o: Partial<LifecycleProps> = {}): LifecycleProps => ({
  status: "active", oid: "EX-001", closed_at: null, retention_years: 25, retain_until: null, retain_until_preview: "2051-12-18",
  preconditions: allOk, current: null, history: [], archive: null,
  can_request: ["close"], can_decide: false, can_reject: false, can_withdraw: false, preconditions_changed: false,
  sign: { signer_name: "LEAD 花子（lead.hanako）", first_reauth: true }, urls,
  ...o,
})
const entry: LifecycleEntry = {
  id: 7, number: "lcr_01HZZZZZZZZZZZZZZZZZZZZZZZ", kind: "close", status: "pending", reason: "最終解析のデータを固定したため",
  requested_by: "DM 太郎", requested_at: "2026-12-18 10:00（Asia/Tokyo）", own: false, decided_by: null, decided_at: null, comment: null, signature: null,
}
const study = { id: 1, oid: "EX-001" }
const archive = (o: Partial<ArchiveInfo> = {}): ArchiveInfo => ({
  number: "arc_01HZZZZZZZZZZZZZZZZZZZZZZZ", status: "requested", requested_at: "2026-12-18 11:00（Asia/Tokyo）", snapshot_at: null,
  built_at: null, unblinded_at: null, verified_at: null, error: null, location: null, manifest_sha256: null, files: null, rows: null,
  verification: null, retry_url: null, tables_sha256: null, retain_until: null, finalized_at: null, purge_readiness: null, purge: null, ...o,
})

beforeEach(() => {
  post.mockClear()
  reload.mockClear()
  postJson.mockReset()
  pageProps.errors = {}
})

describe("終了とアーカイブの画面（DS-13 6 章）", () => {
  it("条件を満たさないときは一覧に印とロック・クエリの画面へのリンクを出し、申請の欄を出さない", () => {
    const pre = allOk.map((p) =>
      p.name === "study_locked" ? { ...p, ok: false } : p.name === "no_open_query" ? { ...p, ok: false, count: 3 } : p,
    )
    wrap(<LifecycleIndex study={study} lifecycle={props({ preconditions: pre, can_request: [] })} />)
    expect(screen.getByTestId("precondition-study_locked").getAttribute("data-ok")).toBe("false")
    expect(screen.getByTestId("precondition-study_active").getAttribute("data-ok")).toBe("true")
    expect(screen.getByTestId("precondition-no_open_query").textContent).toContain("lifecycle.preconditions.count")
    expect(screen.getByText("lifecycle.preconditions.go_locks").getAttribute("href")).toBe("/studies/1/locks")
    expect(screen.getByText("lifecycle.preconditions.go_queries").getAttribute("href")).toBe("/studies/1/queries")
    expect(screen.queryByTestId("lifecycle-preconditions-ok")).toBeNull()
    expect(screen.queryByTestId("lifecycle-request-form")).toBeNull()
    expect(screen.getByTestId("lifecycle-archive").textContent).toContain("lifecycle.archive.none")
  })

  it("条件を満たすと理由（5 文字以上）を入れて確かめの窓から終了を申請する（署名なし）", async () => {
    wrap(<LifecycleIndex study={study} lifecycle={props()} />)
    expect(screen.getByTestId("lifecycle-preconditions-ok")).toBeTruthy()
    expect(screen.queryByText("lifecycle.preconditions.go_locks")).toBeNull() // 満たした条件にはリンクを出さない
    expect(screen.queryByText("lifecycle.preconditions.go_queries")).toBeNull()
    const button = screen.getByTestId("lifecycle-request") as HTMLButtonElement
    expect(button.textContent).toContain("lifecycle.request.close")
    fireEvent.change(screen.getByTestId("lifecycle-reason"), { target: { value: "短い理由" } })
    expect(button.disabled).toBe(true)
    fireEvent.change(screen.getByTestId("lifecycle-reason"), { target: { value: "データを固定した" } })
    expect(button.disabled).toBe(false)
    fireEvent.click(button)
    fireEvent.click(await screen.findByTestId("lifecycle-request-submit"))
    expect(post).toHaveBeenCalledWith("/studies/1/lifecycle", { kind: "close", reason: "データを固定した" }, expect.anything())
    expect(postJson).not.toHaveBeenCalled()
  })

  it("承認する人はコメントなしでも署名して承認でき、却下は理由 5 文字以上。署名の窓に意味・保存期間・満了日・申請の理由", async () => {
    postJson.mockResolvedValue({ ok: true, message: "終了しました" })
    const u = { ...urls, approve: "/studies/1/lifecycle/7/approve", reject: "/studies/1/lifecycle/7/reject" }
    wrap(<LifecycleIndex study={study} lifecycle={props({ can_request: [], current: entry, can_decide: true, can_reject: true, urls: u })} />)
    expect(screen.getByTestId("lifecycle-current-entry").textContent).toContain("最終解析のデータを固定したため")
    const reject = screen.getByTestId("lifecycle-reject") as HTMLButtonElement
    expect(reject.disabled).toBe(true)
    fireEvent.change(screen.getByTestId("lifecycle-comment"), { target: { value: "監査を待つ" } })
    expect(reject.disabled).toBe(false)
    fireEvent.click(reject)
    fireEvent.click(await screen.findByTestId("lifecycle-reject-submit"))
    expect(post).toHaveBeenCalledWith("/studies/1/lifecycle/7/reject", { comment: "監査を待つ" }, expect.anything())

    fireEvent.change(screen.getByTestId("lifecycle-comment"), { target: { value: "" } })
    fireEvent.click(screen.getByTestId("lifecycle-approve"))
    expect((await screen.findByTestId("sign-meaning")).textContent).toContain("lifecycle.meanings.close")
    expect(screen.getByTestId("sign-targets").textContent).toContain("lifecycle.sign_target_close")
    expect(screen.getByTestId("lifecycle-sign-text").textContent).toContain("最終解析のデータを固定したため")
    fireEvent.change(screen.getByTestId("sign-login"), { target: { value: "lead.hanako" } })
    fireEvent.change(screen.getByTestId("sign-password"), { target: { value: "pw" } })
    fireEvent.click(screen.getByTestId("sign-submit"))
    await waitFor(() =>
      expect(postJson).toHaveBeenCalledWith("/studies/1/lifecycle/7/approve", { comment: "", login: "lead.hanako", password: "pw" }),
    )
  })

  it("自分の申請は待つ・取り下げだけ。条件が崩れたら承認のボタンを出さず知らせる（却下はできる）", () => {
    const own = wrap(
      <LifecycleIndex study={study} lifecycle={props({ can_request: [], current: { ...entry, own: true }, can_withdraw: true,
        urls: { ...urls, withdraw: "/studies/1/lifecycle/7/withdraw" } })} />,
    )
    expect(screen.getByTestId("lifecycle-waiting").textContent).toContain("lifecycle.own_request")
    expect(screen.getByTestId("lifecycle-withdraw")).toBeTruthy()
    expect(screen.queryByTestId("lifecycle-approve")).toBeNull()
    own.unmount()
    wrap(<LifecycleIndex study={study} lifecycle={props({ can_request: [], current: entry, can_reject: true, preconditions_changed: true,
      urls: { ...urls, reject: "/studies/1/lifecycle/7/reject" } })} />)
    expect(screen.getByTestId("lifecycle-preconditions-changed")).toBeTruthy()
    expect(screen.queryByTestId("lifecycle-approve")).toBeNull()
    expect(screen.getByTestId("lifecycle-reject")).toBeTruthy()
    expect(screen.queryByTestId("lifecycle-waiting")).toBeNull() // 却下できる人には「承認を待っています」を出さない
  })

  it("終了した試験は条件を出さず再開を申請でき、アーカイブの状態と申請の履歴（署名）を出す。誤りは上に出す", async () => {
    pageProps.errors = { lifecycle: "決定を待つ申請があります。" }
    const approved: LifecycleEntry = { ...entry, id: 6, status: "approved", decided_by: "LEAD 花子", decided_at: "2026-12-18 11:00（Asia/Tokyo）",
      comment: "確かめた", signature: { signer: "LEAD 花子（lead.hanako）", at: "2026-12-18 11:00（Asia/Tokyo）" } }
    wrap(<LifecycleIndex study={study} lifecycle={props({ status: "closed", closed_at: "2026-12-18 11:00（Asia/Tokyo）", retain_until: "2051-12-18",
      can_request: ["reopen"], history: [approved],
      archive: archive() })} />)
    expect(screen.getByTestId("lifecycle-error").textContent).toContain("決定を待つ申請があります。")
    expect(screen.getByTestId("lifecycle-state").textContent).toContain("lifecycle.states.closed")
    expect(screen.queryByTestId("lifecycle-preconditions")).toBeNull()
    expect(screen.getByText("2051-12-18")).toBeTruthy()
    expect(screen.getByTestId("lifecycle-archive-status").textContent).toContain("lifecycle.archive.statuses.requested")
    expect(screen.getByTestId("lifecycle-archive").textContent).toContain("lifecycle.archive.pending_worker")
    expect(screen.getByTestId("lifecycle-history").textContent).toContain("LEAD 花子（lead.hanako）")
    expect(screen.getByTestId("lifecycle-request-form").textContent).toContain("lifecycle.request.reopen_hint")
    fireEvent.change(screen.getByTestId("lifecycle-reason"), { target: { value: "監査の指摘で直す" } })
    fireEvent.click(screen.getByTestId("lifecycle-request"))
    fireEvent.click(await screen.findByTestId("lifecycle-request-submit"))
    expect(post).toHaveBeenCalledWith("/studies/1/lifecycle", { kind: "reopen", reason: "監査の指摘で直す" }, expect.anything())
  })

  it("作成中のアーカイブは 5 秒ごとに読み直し、検証済みになると読み直さず、結果（抽出時点・中身・置き場所・manifest・検証）を出す", () => {
    vi.useFakeTimers()
    try {
      const closed = { status: "closed" as const, closed_at: "2026-12-18 11:00（Asia/Tokyo）", can_request: [] }
      const view = wrap(<LifecycleIndex study={study} lifecycle={props({ ...closed, archive: archive({ status: "built",
        built_at: "2026-12-18 11:05（Asia/Tokyo）" }) })} />)
      expect(screen.getByTestId("lifecycle-archive-building").textContent).toContain("lifecycle.archive.pending_verify")
      act(() => vi.advanceTimersByTime(4999))
      expect(reload).not.toHaveBeenCalled()
      act(() => vi.advanceTimersByTime(1))
      expect(reload).toHaveBeenCalledWith({ only: ["lifecycle"] })
      view.unmount()
      reload.mockClear()
      wrap(<LifecycleIndex study={study} lifecycle={props({ ...closed, archive: archive({ status: "verified",
        snapshot_at: "2026-12-18 11:01（Asia/Tokyo）", built_at: "2026-12-18 11:05（Asia/Tokyo）", unblinded_at: "2026-12-18 11:06（Asia/Tokyo）",
        verified_at: "2026-12-18 11:07（Asia/Tokyo）", location: "archive/EX-001/arc_01HZZZZZZZZZZZZZZZZZZZZZZZ", manifest_sha256: "ab".repeat(32),
        files: 120, rows: 3456, verification: { tool: "verify_archive.py 1.0", files: 122, tables: 80 } }) })} />)
      act(() => vi.advanceTimersByTime(10_000))
      expect(reload).not.toHaveBeenCalled()
      const card = screen.getByTestId("lifecycle-archive").textContent ?? ""
      for (const key of ["snapshot_at", "unblinded_at", "verified_at", "contents", "location", "manifest_sha256", "verification"]) {
        expect(card).toContain(`lifecycle.archive.${key}`)
      }
      expect(card).toContain("archive/EX-001/arc_01HZZZZZZZZZZZZZZZZZZZZZZZ")
      expect(card).toContain("ab".repeat(32))
      expect(screen.queryByTestId("lifecycle-archive-building")).toBeNull()
      expect(screen.queryByTestId("lifecycle-archive-retry")).toBeNull()
    } finally {
      vi.useRealTimers()
    }
  })

  it("失敗したアーカイブは失敗の内容を出し、作り直せる人には確かめの窓から作り直しを送る", async () => {
    const failed = archive({ status: "failed", error: "作成: Failed: ブラウザがありません", retry_url: "/studies/1/lifecycle/archive_retry" })
    const view = wrap(<LifecycleIndex study={study} lifecycle={props({ status: "closed", can_request: [], archive: { ...failed, retry_url: null } })} />)
    expect(screen.getByTestId("lifecycle-archive-error").textContent).toBe("作成: Failed: ブラウザがありません")
    expect(screen.queryByTestId("lifecycle-archive-retry")).toBeNull()
    expect(screen.queryByTestId("lifecycle-archive-building")).toBeNull()
    view.unmount()
    wrap(<LifecycleIndex study={study} lifecycle={props({ status: "closed", can_request: [], archive: failed })} />)
    fireEvent.click(screen.getByTestId("lifecycle-archive-retry"))
    expect(post).not.toHaveBeenCalled()
    fireEvent.click(await screen.findByTestId("lifecycle-archive-retry-submit"))
    expect(post).toHaveBeenCalledWith("/studies/1/lifecycle/archive_retry", {}, expect.anything())
  })

  it("検証済みのアーカイブがある終了した試験は、確定と再開から種類を選んでから申請する（16-4）", async () => {
    wrap(<LifecycleIndex study={study} lifecycle={props({ status: "closed", can_request: ["finalize", "reopen"],
      archive: archive({ status: "verified" }) })} />)
    const form = screen.getByTestId("lifecycle-request-form")
    expect(form.textContent).toContain("lifecycle.request.choose_title")
    expect(form.textContent).toContain("lifecycle.request.finalize_hint")
    expect(form.textContent).toContain("lifecycle.request.reopen_hint")
    fireEvent.change(screen.getByTestId("lifecycle-reason"), { target: { value: "中身を確かめたため" } })
    const button = screen.getByTestId("lifecycle-request") as HTMLButtonElement
    expect(button.disabled).toBe(true) // 種類を選ぶまで送れない
    fireEvent.click(screen.getByTestId("lifecycle-kind-finalize"))
    expect(button.disabled).toBe(false)
    expect(form.textContent).toContain("lifecycle.request.finalize_title")
    expect(button.textContent).toContain("lifecycle.request.finalize")
    fireEvent.click(button)
    fireEvent.click(await screen.findByTestId("lifecycle-request-submit"))
    expect(post).toHaveBeenCalledWith("/studies/1/lifecycle", { kind: "finalize", reason: "中身を確かめたため" }, expect.anything())
  })

  it("確定の承認の署名の窓に、アーカイブの番号・抽出時点・manifest と表の要約値の SHA-256・満了日を出す（16-4）", async () => {
    const u = { ...urls, approve: "/studies/1/lifecycle/8/approve", reject: "/studies/1/lifecycle/8/reject" }
    wrap(<LifecycleIndex study={study} lifecycle={props({ status: "closed", current: { ...entry, id: 8, kind: "finalize" }, can_decide: true,
      can_reject: true, urls: u, archive: archive({ status: "verified", snapshot_at: "2026-12-18 11:01（Asia/Tokyo）",
        manifest_sha256: "ab".repeat(32), tables_sha256: "cd".repeat(32), retain_until: "2041-12-18" }) })} />)
    fireEvent.click(screen.getByTestId("lifecycle-approve"))
    expect((await screen.findByTestId("sign-meaning")).textContent).toContain("lifecycle.meanings.finalize")
    expect(screen.getByTestId("sign-targets").textContent).toContain("lifecycle.sign_target_finalize")
    const text = screen.getByTestId("lifecycle-sign-finalize").textContent ?? ""
    for (const key of ["snapshot_at", "manifest", "tables", "retain_until"]) expect(text).toContain(`lifecycle.sign_finalize.${key}`)
    expect(screen.getByText("lifecycle.warning_finalize")).toBeTruthy()
  })

  it("確定の後は DB からの削除の前提と進み具合を出し、保持期限を記録するまでと削除中だけ読み直す（16-4）", () => {
    vi.useFakeTimers()
    try {
      const ready = (ok: Partial<Record<PurgeReadiness["name"], boolean>>): PurgeReadiness[] =>
        (["object_lock", "audit_verify", "sig_verify", "audit_export"] as const).map((name) => ({
          name, ok: ok[name] ?? false, at: ok[name] ? "2026-12-19 02:00（Asia/Tokyo）" : null, value: name === "audit_export" ? 120 : null,
        }))
      const closed = { status: "archived" as const, can_request: [] }
      const purge = { started_at: null, finished_at: null, detached: 0, tables: 9, deleted: null, verified_at: null }
      const first = wrap(<LifecycleIndex study={study} lifecycle={props({ ...closed, archive: archive({ status: "finalized",
        finalized_at: "2026-12-18 12:00（Asia/Tokyo）", purge_readiness: ready({}), purge }) })} />)
      expect(screen.getByTestId("purge-ready-object_lock").getAttribute("data-ok")).toBe("false")
      expect(screen.getByTestId("purge-ready-audit_verify").textContent).toContain("lifecycle.archive.readiness.waiting.audit_verify")
      expect(screen.getByTestId("lifecycle-purge-note").textContent).toBe("lifecycle.archive.readiness.not_yet")
      expect(screen.getByTestId("lifecycle-archive").textContent).toContain("lifecycle.archive.finalized_at")
      act(() => vi.advanceTimersByTime(5000))
      expect(reload).toHaveBeenCalledTimes(1) // 保持期限の記録（確定の承認の後のワーカー）を待つ
      first.unmount()
      reload.mockClear()

      const ok = ready({ object_lock: true, audit_verify: true, sig_verify: true, audit_export: true })
      const second = wrap(<LifecycleIndex study={study} lifecycle={props({ ...closed, archive: archive({ status: "finalized", purge_readiness: ok,
        purge }) })} />)
      expect(screen.getByTestId("purge-ready-audit_export").getAttribute("data-ok")).toBe("true")
      expect(screen.getByTestId("purge-ready-audit_export").textContent).toContain("lifecycle.archive.readiness.done.audit_export")
      expect(screen.getByTestId("lifecycle-purge-note").textContent).toBe("lifecycle.archive.readiness.all_ok")
      act(() => vi.advanceTimersByTime(10_000))
      expect(reload).not.toHaveBeenCalled() // 検証と外部保管は毎日の定期処理なので待たない
      second.unmount()

      const third = wrap(<LifecycleIndex study={study} lifecycle={props({ ...closed, archive: archive({ status: "purging", purge_readiness: ok,
        purge: { ...purge, started_at: "2026-12-19 03:00（Asia/Tokyo）", detached: 4 } }) })} />)
      expect(screen.getByTestId("lifecycle-purge").textContent).toContain("lifecycle.archive.purge.detached_value")
      expect(screen.getByTestId("lifecycle-purge-note").textContent).toBe("lifecycle.archive.purge.purging")
      act(() => vi.advanceTimersByTime(5000))
      expect(reload).toHaveBeenCalledTimes(1)
      third.unmount()
      reload.mockClear()

      wrap(<LifecycleIndex study={study} lifecycle={props({ ...closed, archive: archive({ status: "purged", purge_readiness: ok,
        purge: { ...purge, started_at: "2026-12-19 03:00（Asia/Tokyo）", detached: 9, finished_at: "2026-12-19 03:05（Asia/Tokyo）", deleted: 4321,
          verified_at: "2026-12-19 03:04（Asia/Tokyo）" } }) })} />)
      const panel = screen.getByTestId("lifecycle-purge").textContent ?? ""
      for (const key of ["started_at", "detached", "verified_at", "finished_at", "deleted"]) expect(panel).toContain(`lifecycle.archive.purge.${key}`)
      expect(screen.getByTestId("lifecycle-purge-note").textContent).toBe("lifecycle.archive.purge.purged")
      act(() => vi.advanceTimersByTime(10_000))
      expect(reload).not.toHaveBeenCalled()
    } finally {
      vi.useRealTimers()
    }
  })
})
