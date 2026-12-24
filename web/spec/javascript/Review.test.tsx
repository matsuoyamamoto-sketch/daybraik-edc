// 電子署名・SDV・フリーズとロック（DS-10）の画面の部品を jsdom で描画する: 署名のダイアログ（最初の署名はログイン ID も、まとめての署名は
// 対象をすべて送る、失敗の表示）、署名のカード（署名できない理由）、署名の一覧の選択、フォームの画面の SDV の印・記録・取り消し、
// フリーズ・ロックのメニューと表示、フリーズとロックの違いの説明、キーオープンのカード（DS-09 8.1）。Inertia（router・usePage）と postJson はテストの代わりのものに置き換える
import { MantineProvider } from "@mantine/core"
import { ModalsProvider } from "@mantine/modals"
import { Notifications } from "@mantine/notifications"
import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { FormEntryProps } from "@/types/data_capture"
import type { SignatureCard as CardProps, SignatureRow } from "@/types/review"
import type { KeyOpenProps } from "@/types/randomization"
import { formReview, lockMenu } from "./reviewFixtures"

const { post, reload, postJson, pageProps } = vi.hoisted(() => ({
  post: vi.fn(),
  reload: vi.fn(),
  postJson: vi.fn(),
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

import { LockBanner, LockMenuButton } from "@/components/review/LockControls"
import SignatureCard from "@/components/review/SignatureCard"
import SignDialog from "@/components/review/SignDialog"
import FormEntry from "@/pages/Forms/Entry"
import KeyOpenIndex from "@/pages/KeyOpen/Index"
import LocksIndex, { LockDiff } from "@/pages/Locks/Index"
import SignaturesIndex from "@/pages/Signatures/Index"

const wrap = (node: ReactNode) =>
  render(
    <MantineProvider env="test">
      <ModalsProvider>
        <Notifications />
        {node}
      </ModalsProvider>
    </MantineProvider>,
  )

beforeEach(() => {
  post.mockClear()
  reload.mockClear()
  postJson.mockReset()
  pageProps.errors = {}
})

describe("署名のダイアログ", () => {
  const base = {
    opened: true,
    onClose: vi.fn(),
    url: "/studies/1/signatures",
    targetType: "subject" as const,
    meaning: "責任医師として内容を確認しました",
    signerName: "医師 一郎",
  }

  it("そのセッションで最初の署名はログイン ID とパスワード、まとめての署名は対象をすべて送り、成功したら読み直す", async () => {
    postJson.mockResolvedValue({ ok: true, count: 2, message: "2 件に署名しました。" })
    wrap(<SignDialog {...base} firstReauth targets={[{ id: 11, label: "11-001" }, { id: 12, label: "11-002" }]} />)
    expect(screen.getByTestId("sign-meaning").textContent).toContain("責任医師として内容を確認しました")
    expect(screen.getByText("signatures.dialog.title_batch")).toBeTruthy()
    const submit = screen.getByTestId("sign-submit") as HTMLButtonElement
    fireEvent.change(screen.getByTestId("sign-password"), { target: { value: "pw" } })
    expect(submit.disabled).toBe(true) // ログイン ID がまだ
    fireEvent.change(screen.getByTestId("sign-login"), { target: { value: "dr.ichiro" } })
    expect(submit.disabled).toBe(false)
    await act(async () => fireEvent.click(submit))
    expect(postJson).toHaveBeenCalledWith("/studies/1/signatures", { target_type: "subject", target_ids: [11, 12], login: "dr.ichiro", password: "pw" })
    expect(reload).toHaveBeenCalledTimes(1)
  })

  it("2 回目からはパスワードだけ。失敗は文言を出し、ロックされたら閉じるとき読み直す", async () => {
    postJson.mockResolvedValue({ ok: false, code: "REAUTH_REQUIRED", message: "パスワードが違います", locked: true, first_reauth: false })
    const onClose = vi.fn()
    wrap(<SignDialog {...base} onClose={onClose} firstReauth={false} targets={[{ id: 11, label: "11-001" }]} />)
    expect(screen.queryByTestId("sign-login")).toBeNull()
    fireEvent.change(screen.getByTestId("sign-password"), { target: { value: "x" } })
    await act(async () => fireEvent.click(screen.getByTestId("sign-submit")))
    expect(postJson.mock.calls[0][1]).toEqual({ target_type: "subject", target_ids: [11], login: undefined, password: "x" })
    expect(screen.getByTestId("sign-error").textContent).toBe("signatures.dialog.locked")
    expect((screen.getByTestId("sign-submit") as HTMLButtonElement).disabled).toBe(true)
    fireEvent.click(screen.getByRole("button", { name: "common.cancel" }))
    expect(onClose).toHaveBeenCalled()
    expect(reload).toHaveBeenCalledTimes(1)
  })
})

const card = (overrides: Partial<CardProps> = {}): CardProps => ({
  target_type: "subject",
  target_id: 2,
  target_ref: "11-001",
  status: "unsigned",
  current: null,
  history: [],
  meaning: "責任医師として内容を確認しました",
  signer_name: "医師 一郎",
  open_queries: 0,
  frozen: false,
  blockers: [],
  permitted: true,
  can_sign: true,
  incomplete: [],
  missing: [],
  forms_total: 3,
  ...overrides,
})

describe("署名のカード", () => {
  it("入力完了でないフォームがあれば理由とフォームを示し、署名のボタンを押せない", () => {
    wrap(
      <SignatureCard
        card={card({ blockers: ["incomplete"], can_sign: false, incomplete: [{ label: "SCR / VS", href: "/f/1" }] })}
        signUrl="/s"
        firstReauth={false}
      />,
    )
    expect((screen.getByTestId("signature-sign") as HTMLButtonElement).disabled).toBe(true)
    expect(screen.getByTestId("signature-blockers").textContent).toContain("signatures.blockers.incomplete")
    expect(screen.getByRole("link", { name: "SCR / VS" }).getAttribute("href")).toBe("/f/1")
  })

  it("署名の権限がなければ状態だけを出す。無効になった署名は履歴に出す", () => {
    const past = { id: 7, signer_name: "医師 一郎", signed_at: "2026-12-01 10:00（Asia/Tokyo）", reauth_kind: "password" as const, valid: false,
                   invalidated_at: "2026-12-02 09:00（Asia/Tokyo）", invalidated_reason: "値の変更（VS.SYSBP）", batch: 1 }
    wrap(<SignatureCard card={card({ status: "invalidated", permitted: false, can_sign: false, history: [past] })} signUrl="/s" firstReauth={false} />)
    expect(screen.queryByTestId("signature-sign")).toBeNull()
    expect(screen.getByTestId("signature-status").textContent).toBe("signatures.statuses.invalidated")
    fireEvent.click(screen.getByRole("button", { name: "signatures.card.history" }))
    expect(screen.getByTestId("signature-history").textContent).toContain("値の変更（VS.SYSBP）")
  })
})

describe("署名の一覧", () => {
  const row = (no: string, id: number, ready: boolean): SignatureRow => ({
    target_id: id, subject_id: id, subject_no: no, subject_status: "enrolled", is_test: false, site_code: "11", forms: 3,
    incomplete: ready ? 0 : 1, open_queries: 0, lock_level: null, state: ready ? "ready" : "in_progress", ready, signed_at: null,
    form_label: null, href: `/studies/1/subjects/${id}`,
  })
  const props = {
    study: { id: 1, oid: "EX-001" },
    settings: { enabled: true, level: "subject", forms: [], target_type: "subject" as const },
    filters: {},
    sites: [{ id: 5, site_code: "11" }],
    list: { total: 3, page: 1, per_page: 100, rows: [row("11-001", 1, true), row("11-002", 2, false), row("11-003", 3, true)] },
    meaning: "責任医師として内容を確認しました",
    signer_name: "医師 一郎",
    reauth: { first: false },
    max: 100,
    urls: { sign: "/studies/1/signatures", index: "/studies/1/signatures" },
  }

  it("署名できる行だけを選べ、すべて選ぶと署名できる行だけをまとめて署名する", () => {
    wrap(<SignaturesIndex {...props} />)
    expect(screen.queryByTestId("signature-select-11-002")).toBeNull()
    const button = screen.getByTestId("signatures-sign-selected") as HTMLButtonElement
    expect(button.disabled).toBe(true)
    fireEvent.click(screen.getByTestId("signatures-select-all"))
    expect(button.disabled).toBe(false)
    fireEvent.click(button)
    const targets = within(screen.getByTestId("sign-targets")).getAllByRole("listitem").map((e) => e.textContent)
    expect(targets).toEqual(["11-001", "11-003"])
  })
})

const choice = (code: string) => ({ code, label: code, retired: false })
const entry = (review: FormEntryProps["review"], canEdit = false): FormEntryProps => ({
  study: { id: 1, oid: "EX-001" },
  subject: { id: 2, subject_no: "11-001", status: "enrolled", site_code: "11", href: "/studies/1/subjects/2" },
  event: { id: 3, oid: "SCR", repeat_no: 1, name: "スクリーニング" },
  form: {
    oid: "IE", name: "適格性確認", instructions: null, version: "u1",
    groups: [
      {
        oid: "IE_MAIN", label: null, repeating: false, layout: "vertical",
        items: ["IEYN", "IEDT"].map((oid) => ({
          oid, label: oid, data_type: "single_choice", required: true, control: "radio", unit: null, help: null, length: null,
          significant_digits: null, range: null, show_if: null, derivation: null, retired: false, choices: [choice("Y"), choice("N")],
        })),
      },
    ],
  },
  form_instance: { id: 9, entry_status: "complete", lock_version: 4, completed_at: null, completed_by: null, version_id: 7 },
  rows: {
    IE_MAIN: [{ id: "1", row_no: 1, removed: false, remove_reason: null, values: {
      IEYN: { value: "Y", state: "value", source: "entry", version: 2 }, IEDT: { value: "N", state: "value", source: "entry", version: 1 } } }],
  },
  logic: { hidden: [], derived: {}, errors: {} },
  can_edit: canEdit,
  checks: { warnings: [] },
  queries: null,
  review,
  urls: { save: "/save", evaluate: "/evaluate", reopen: "/reopen", history: "/history" },
})

describe("フォームの画面の SDV", () => {
  const sdv = {
    marks: {
      "IE_MAIN.1.IEYN": { item_data_id: 101, version: 2, required: true, status: "modified" as const, record_id: 5, by: "モニター 一郎",
                          at: "2026-12-01 10:00（Asia/Tokyo）", prev_version: 1, previous: "N" },
      "IE_MAIN.1.IEDT": { item_data_id: 102, version: 1, required: true, status: "done" as const, record_id: 6, by: "モニター 一郎", at: "2026-12-01 10:00（Asia/Tokyo）" },
    },
    required: 2, done: 1, modified: 1, can_record: true,
    urls: { record: "/studies/1/sdv", revoke: "/studies/1/sdv/revoke" }, form_instance_id: 9, return_to: null as string | null,
  }

  it("項目ごとに印を出し、SDV の後に修正された値には SDV した値を示す。選んだ項目を記録する", () => {
    wrap(<FormEntry {...entry(formReview({ sdv }))} />)
    expect(screen.getByTestId("IE_MAIN.1.IEYN-sdv").getAttribute("data-sdv")).toBe("modified")
    expect(screen.getByTestId("IE_MAIN.1.IEDT-sdv").getAttribute("data-sdv")).toBe("done")
    expect(screen.getByTestId("sdv-modified-note").textContent).toBe("sdv.mark.previous")
    const selected = screen.getByTestId("sdv-record-selected") as HTMLButtonElement
    expect(selected.disabled).toBe(true)
    fireEvent.click(screen.getByTestId("IE_MAIN.1.IEYN-sdv-check"))
    fireEvent.click(selected)
    expect(post).toHaveBeenCalledWith("/studies/1/sdv", { form_instance_id: 9, scope: "items", item_data_ids: [101], back: "/" }, expect.anything())

    fireEvent.click(screen.getByTestId("sdv-record-form"))
    expect(post).toHaveBeenLastCalledWith("/studies/1/sdv", { form_instance_id: 9, scope: "form", item_data_ids: undefined, back: "/" }, expect.anything())
    expect(screen.queryByTestId("sdv-back-to-list")).toBeNull()
  })

  it("SDV の一覧から開いたときは一覧へ戻るリンクを出し、記録に戻り先を付ける", () => {
    wrap(<FormEntry {...entry(formReview({ sdv: { ...sdv, return_to: "/studies/1/sdv?status=todo" } }))} />)
    expect(screen.getByTestId("sdv-back-to-list").getAttribute("href")).toBe("/studies/1/sdv?status=todo")
    fireEvent.click(screen.getByTestId("sdv-record-form"))
    expect(post).toHaveBeenLastCalledWith(
      "/studies/1/sdv",
      { form_instance_id: 9, scope: "form", item_data_ids: undefined, back: "/", return_to: "/studies/1/sdv?status=todo" },
      expect.anything(),
    )
  })

  it("SDV 済みの印から理由を付けて取り消す", () => {
    wrap(<FormEntry {...entry(formReview({ sdv }))} />)
    fireEvent.click(screen.getByTestId("IE_MAIN.1.IEDT-sdv"))
    const submit = screen.getByTestId("sdv-revoke-submit") as HTMLButtonElement
    expect(submit.disabled).toBe(true)
    fireEvent.change(screen.getByTestId("sdv-revoke-reason"), { target: { value: "別の症例と取り違えた" } })
    fireEvent.click(submit)
    expect(post).toHaveBeenCalledWith("/studies/1/sdv/revoke", { record_id: 6, reason: "別の症例と取り違えた", back: "/" }, expect.anything())
  })

  it("保存していない入力があれば SDV を記録できない", () => {
    wrap(<FormEntry {...entry(formReview({ sdv }), true)} />)
    fireEvent.click(screen.getAllByRole("radio", { name: "N" })[0])
    expect((screen.getByTestId("sdv-record-form") as HTMLButtonElement).disabled).toBe(true)
  })

  it("SDV の権限がなければ印もバーも出さない", () => {
    wrap(<FormEntry {...entry(formReview())} />)
    expect(screen.queryByTestId("IE_MAIN.1.IEYN-sdv")).toBeNull()
    expect(screen.queryByTestId("sdv-bar")).toBeNull()
  })
})

describe("フリーズ・ロック", () => {
  it("フリーズとロックの違いを、操作ごとのできる・できないと、かけるとき・解除で示す", () => {
    wrap(<LockDiff />)
    const rows = within(screen.getByTestId("locks-diff")).getAllByRole("row").map((r) => Array.from(r.querySelectorAll("td")).map((c) => c.textContent))
    expect(rows.filter((r) => r.length > 0)).toEqual([
      ["locks.diff.rows.data", "locks.diff.cannot", "locks.diff.cannot"],
      ["locks.diff.rows.visit", "locks.diff.cannot", "locks.diff.cannot"],
      ["locks.diff.rows.query", "locks.diff.can", "locks.diff.cannot"],
      ["locks.diff.rows.review", "locks.diff.can", "locks.diff.cannot"],
      ["locks.diff.rows.view", "locks.diff.can", "locks.diff.can"],
      ["locks.diff.apply", "locks.diff.apply_freeze", "locks.diff.apply_lock"],
      ["locks.diff.release", "locks.diff.release_freeze", "locks.diff.release_lock"],
    ])
  })

  it("操作がなければメニューを出さない", () => {
    wrap(<LockMenuButton menu={lockMenu()} />)
    expect(screen.queryByTestId("lock-menu")).toBeNull()
  })

  it("かけるときは理由を付けて送る", async () => {
    wrap(<LockMenuButton menu={lockMenu({ can_apply: ["freeze", "lock"] })} />)
    fireEvent.click(screen.getByTestId("lock-menu"))
    fireEvent.click(await screen.findByTestId("lock-apply-lock"))
    const submit = await screen.findByTestId("lock-submit")
    expect((submit as HTMLButtonElement).disabled).toBe(true)
    fireEvent.change(screen.getByTestId("lock-reason"), { target: { value: "DB 固定" } })
    fireEvent.click(submit)
    expect(post).toHaveBeenCalledWith("/studies/1/locks", { scope: "form", target_id: 9, level: "lock", reason: "DB 固定", back: "/" }, expect.anything())
  })

  it("自分の対象のロックには解除の申請を出し、かかっているものと申請中を表示する", async () => {
    const lock = { id: 4, scope: "subject" as const, level: "lock" as const, reason: "固定", by: "DM 太郎", at: "2026-12-09 10:00（Asia/Tokyo）",
                   own: true, target: "11-001", href: null, site_code: "11", request: null, can_release: false, can_request: true }
    const menu = lockMenu({ scope: "subject", target_id: 2, level: "lock", locks: [lock] })
    wrap(
      <>
        <LockMenuButton menu={menu} />
        <LockBanner menu={{ ...menu, locks: [{ ...lock, request: { id: 1, by: "DM 花子", reason: "修正", at: null, own: false } }] }} />
      </>,
    )
    expect(screen.getByTestId("lock-banner").textContent).toContain("locks.banner.pending")
    fireEvent.click(screen.getByTestId("lock-menu"))
    expect(screen.queryByTestId("lock-apply-freeze")).toBeNull()
    fireEvent.click(await screen.findByTestId("lock-request"))
    fireEvent.change(await screen.findByTestId("lock-reason"), { target: { value: "値の修正のため" } })
    fireEvent.click(screen.getByTestId("lock-submit"))
    await waitFor(() =>
      expect(post).toHaveBeenCalledWith("/studies/1/locks/request_release", { lock_id: 4, reason: "値の修正のため", back: "/" }, expect.anything()),
    )
  })

  it("フリーズ・ロック中のフォームは入力できず、閲覧だけの注記の代わりにかかっているものを示す", () => {
    const review = formReview({ lock_level: "freeze", locks: lockMenu({ level: "freeze", locks: [
      { id: 3, scope: "study", level: "freeze", reason: "中間解析", by: "DM 太郎", at: null, own: false, target: "EX-001", href: null,
        site_code: null, request: null, can_release: false, can_request: false }] }) })
    wrap(<FormEntry {...entry(review)} />)
    expect(screen.getByTestId("lock-banner")).toBeTruthy()
    expect(screen.queryByText("form.read_only")).toBeNull()
  })
})

describe("キーオープンの画面（DS-09 8.1）", () => {
  const entry = { id: 5, status: "pending" as const, reason: "最終解析のため", requested_by: "DM 太郎", requested_at: "2026-12-15 10:00（Asia/Tokyo）",
                  own: false, decided_by: null, decided_at: null, comment: null,
                  signatures: [{ meaning: "試験の全症例の割付群を開くことを申請します", signer: "DM 太郎（dm.taro）", at: "2026-12-15 10:00（Asia/Tokyo）" }] }
  const card = (o: Partial<KeyOpenProps> = {}): KeyOpenProps => ({
    state: "ready", allocations: 12, current: null, history: [], lock_released: false,
    can_request: true, can_decide: false, can_reject: false, can_withdraw: false,
    sign: { signer_name: "DM 太郎（dm.taro）", first_reauth: true, meanings: { request: "申請の文", approve: "承認の文" } },
    urls: { request: "/studies/1/key_open", approve: null, reject: null, withdraw: null, locks: "/studies/1/locks" },
    ...o,
  })
  const study = { id: 1, oid: "EX-001" }

  it("理由を入れてから署名のダイアログを開き、理由を添えて申請する。群は出さない", async () => {
    postJson.mockResolvedValue({ ok: true, message: "申請しました" })
    wrap(<KeyOpenIndex study={study} key_open={card()} />)
    const button = screen.getByTestId("key-open-request") as HTMLButtonElement
    expect(button.disabled).toBe(true)
    fireEvent.change(screen.getByTestId("key-open-reason"), { target: { value: "DB を固定したため" } })
    fireEvent.click(button)
    expect((await screen.findByTestId("sign-meaning")).textContent).toContain("申請の文")
    expect(screen.getByTestId("key-open-sign-text").textContent).toContain("DB を固定したため")
    fireEvent.change(screen.getByTestId("sign-login"), { target: { value: "dm.taro" } })
    fireEvent.change(screen.getByTestId("sign-password"), { target: { value: "pw" } })
    fireEvent.click(screen.getByTestId("sign-submit"))
    await waitFor(() =>
      expect(postJson).toHaveBeenCalledWith("/studies/1/key_open", { reason: "DB を固定したため", login: "dm.taro", password: "pw" }),
    )
  })

  it("ロックがなければ案内だけ、承認待ちの自分の申請は取り下げだけ、承認済みは取り消せないと出す", () => {
    const { unmount } = wrap(<KeyOpenIndex study={study} key_open={card({ state: "not_locked", can_request: false })} />)
    expect(screen.getByTestId("key-open-not-locked")).toBeTruthy()
    expect(screen.getByTestId("key-open-go-locks").getAttribute("href")).toBe("/studies/1/locks")
    expect(screen.queryByTestId("key-open-request")).toBeNull()
    unmount()
    // フリーズとロックの画面を見られない人（キーオープンの権限だけ）にはリンクを出さない
    const noLocks = wrap(<KeyOpenIndex study={study} key_open={card({ state: "not_locked", can_request: false,
      urls: { request: "/r", approve: null, reject: null, withdraw: null, locks: null } })} />)
    expect(screen.getByTestId("key-open-not-locked")).toBeTruthy()
    expect(screen.queryByTestId("key-open-go-locks")).toBeNull()
    noLocks.unmount()
    const own = card({ state: "pending", can_request: false, can_withdraw: true, current: { ...entry, own: true },
                       urls: { request: "/r", approve: null, reject: null, withdraw: "/studies/1/key_open/5/withdraw", locks: null } })
    const second = wrap(<KeyOpenIndex study={study} key_open={own} />)
    expect(screen.getByTestId("key-open-waiting").textContent).toContain("randomization.key_open.own_request")
    expect(screen.getByTestId("key-open-withdraw")).toBeTruthy()
    expect(screen.queryByTestId("key-open-approve")).toBeNull()
    expect(screen.getByTestId("key-open-signatures").textContent).toContain("試験の全症例の割付群を開くことを申請します")
    second.unmount()
    wrap(<KeyOpenIndex study={study} key_open={card({ state: "done", can_request: false, current: { ...entry, status: "approved" } })} />)
    expect(screen.getByTestId("key-open-done")).toBeTruthy()
    expect(screen.getByTestId("key-open-state").textContent).toContain("randomization.key_open.states.done")
    expect(screen.queryByTestId("key-open-request-form")).toBeNull()
  })

  it("承認する人はコメントを入れて承認（署名）か却下を選ぶ。ロックが解除されていれば承認のボタンを出さない", async () => {
    postJson.mockResolvedValue({ ok: true, message: "承認しました" })
    const urls = { request: "/r", approve: "/studies/1/key_open/5/approve", reject: "/studies/1/key_open/5/reject", withdraw: null, locks: null }
    const { unmount } = wrap(<KeyOpenIndex study={study} key_open={card({ state: "pending", can_request: false, can_decide: true, can_reject: true, current: entry, urls })} />)
    expect(screen.getByTestId("key-open-current").textContent).toContain("最終解析のため")
    const approve = screen.getByTestId("key-open-approve") as HTMLButtonElement
    expect(approve.disabled).toBe(true)
    fireEvent.change(screen.getByTestId("key-open-comment"), { target: { value: "確かめた" } })
    fireEvent.click(screen.getByTestId("key-open-reject"))
    fireEvent.click(await screen.findByTestId("key-open-reject-submit"))
    expect(post).toHaveBeenCalledWith("/studies/1/key_open/5/reject", { comment: "確かめた" }, expect.anything())
    fireEvent.click(approve)
    expect((await screen.findByTestId("sign-meaning")).textContent).toContain("承認の文")
    fireEvent.change(screen.getByTestId("sign-login"), { target: { value: "lead" } })
    fireEvent.change(screen.getByTestId("sign-password"), { target: { value: "pw" } })
    fireEvent.click(screen.getByTestId("sign-submit"))
    await waitFor(() => expect(postJson).toHaveBeenCalledWith(urls.approve, { comment: "確かめた", login: "lead", password: "pw" }))
    unmount()
    wrap(<KeyOpenIndex study={study} key_open={card({ state: "pending", can_request: false, can_decide: false, can_reject: true, lock_released: true, current: entry, urls })} />)
    expect(screen.getByTestId("key-open-lock-released")).toBeTruthy()
    expect(screen.queryByTestId("key-open-approve")).toBeNull()
    expect(screen.getByTestId("key-open-reject")).toBeTruthy()
  })

  it("画面の見出しに状態を出し、却下・取り下げの誤りは画面の上に出す", () => {
    pageProps.errors = { key_open: "この申請は承認待ちではありません。" }
    wrap(<KeyOpenIndex study={study} key_open={card({ state: "pending", can_request: false, current: entry })} />)
    expect(screen.getByText("randomization.key_open.title")).toBeTruthy()
    expect(screen.getByTestId("key-open-state").textContent).toContain("randomization.key_open.states.pending")
    expect(screen.getByTestId("key-open-error").textContent).toContain("この申請は承認待ちではありません。")
  })

  it("フリーズとロックの画面: キーオープンのカードは出さず、キーオープンの後の試験のロックの解除の申請に案内を出す", async () => {
    const lock = { id: 8, scope: "study" as const, level: "lock" as const, reason: "固定", by: "DM 太郎", at: null, own: true, target: "EX-001",
                   href: null, site_code: null, request: null, can_release: false, can_request: true }
    const page = (o: { key_open_done?: boolean }) => (
      <LocksIndex study={{ id: 1, oid: "EX-001" }} locks={[lock]} decided={[]} can_decide={false} study_menu={lockMenu({ scope: "study", target_id: null })}
                  key_open_done={o.key_open_done ?? false}
                  urls={{ decide: "/d", release: "/r", request: "/studies/1/locks/request_release" }} />
    )
    const { unmount } = wrap(page({}))
    expect(screen.queryByTestId("key-open")).toBeNull()
    fireEvent.click(screen.getByTestId("locks-request"))
    await screen.findByTestId("locks-submit")
    expect(screen.queryByTestId("locks-after-key-open")).toBeNull()
    unmount()
    wrap(page({ key_open_done: true }))
    expect(screen.queryByTestId("key-open")).toBeNull()
    fireEvent.click(screen.getByTestId("locks-request"))
    expect((await screen.findByTestId("locks-after-key-open")).textContent).toContain("randomization.key_open.after_lock_release")
  })

  it("キーオープンの後の試験単位のロックの解除の申請には、キーオープンは取り消されないと出す", async () => {
    const lock = { id: 8, scope: "study" as const, level: "lock" as const, reason: "固定", by: "DM 太郎", at: null, own: true, target: "EX-001",
                   href: null, site_code: null, request: null, can_release: false, can_request: true }
    const { unmount } = wrap(<LockMenuButton menu={lockMenu({ scope: "study", target_id: null, level: "lock", locks: [lock], key_open_done: true })} />)
    fireEvent.click(screen.getByTestId("lock-menu"))
    fireEvent.click(await screen.findByTestId("lock-request"))
    expect((await screen.findByTestId("lock-after-key-open")).textContent).toContain("randomization.key_open.after_lock_release")
    unmount()
    wrap(<LockMenuButton menu={lockMenu({ scope: "study", target_id: null, level: "lock", locks: [lock], key_open_done: false })} />)
    fireEvent.click(screen.getByTestId("lock-menu"))
    fireEvent.click(await screen.findByTestId("lock-request"))
    await screen.findByTestId("lock-reason")
    expect(screen.queryByTestId("lock-after-key-open")).toBeNull()
  })
})
