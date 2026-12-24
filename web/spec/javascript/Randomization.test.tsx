// 割付（DS-09 12 章）の部品を jsdom で描画する: 割付の欄（前提・確認のダイアログ・割付の送信）、緊急キーオープンのダイアログ
// （群はダイアログにだけ出し、閉じたら消す）、割付表の確認（層ごとの行数）と登録、非盲検の帯。Inertia・fetch は代わりのもの
import { MantineProvider } from "@mantine/core"
import { fireEvent, render, screen, waitFor, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { RandomizationInfo, SubjectInfo } from "@/types/data_capture"
import type { ListsProps } from "@/types/randomization"

const { post, reload, visit, postJson, postForm, pageProps } = vi.hoisted(() => ({
  post: vi.fn(),
  reload: vi.fn(),
  visit: vi.fn(),
  postJson: vi.fn(),
  postForm: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { post, reload, on: () => () => undefined, visit, get: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))
vi.mock("@/lib/http", () => ({ postJson, postForm, SERVER_CONTACT_EVENT: "edc:server-contact" }))

import RandomizationPanel from "@/components/randomization/RandomizationPanel"
import UnblindedTabs from "@/components/randomization/UnblindedTabs"
import RandomizationLists from "@/pages/Randomization/Lists"

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)

const subject: SubjectInfo = {
  id: 2, subject_no: "11-001", status: "enrolled", is_test: false, lock_version: 3,
  site: { id: 5, site_code: "11", name: "架空病院", status: "enrolling" }, registered_site: null, enrolled_on: "2026-12-01",
  eligibility_confirmed_on: "2026-12-01", randomized_on: null, treatment_ended_on: null, ended_on: null, consent_withdrawn_on: null,
  withdrawal_data_use: null,
  ended: false, transitions: ["enrolled"], status_changed_at: null,
}

const factors = [
  { item: "ECOG.ECOG101", label: "ECOG PS", value: "0（無症状）", level: "0", ok: true },
  { item: "DM.SEX", label: "性別", value: "M（男性）", level: "M", ok: true },
]

const before = (ready: boolean): RandomizationInfo => ({
  stage: 1,
  trigger_event: "RAND",
  target: null,
  multi_stage: false,
  method: "最小化法",
  design: null,
  cohort: null,
  unrandomized: null,
  allocation: null,
  arm: null,
  readiness: {
    ready,
    checks: [
      { key: "status", ok: true, label: "症例の状態: 組み入れ", href: null },
      { key: "eligibility", ok: ready, label: "適格性確認 が入力完了", href: "/forms/ie" },
    ],
    factors,
  },
  unblindings: [],
  can: { allocate: true, unblind: false },
  urls: { allocate: "/studies/1/subjects/2/randomize", unblind: "/studies/1/subjects/2/emergency_unblind" },
})

const after: RandomizationInfo = {
  ...before(true),
  allocation: {
    allocation_no: "R0001", seq: 1, allocated_on: "2026-12-09", allocated_at: "2026-12-09T01:00:00Z", allocated_by: "責任医師",
    stratum: "ECOG.ECOG101=0|DM.SEX=M", factors,
  },
  readiness: null,
  can: { allocate: false, unblind: true },
}

beforeEach(() => {
  post.mockClear()
  reload.mockClear()
  postJson.mockReset()
  postForm.mockReset()
  pageProps.errors = {}
})

describe("割付の欄", () => {
  it("前提を満たさなければ割り付けるボタンを押せない。前提条件と因子の表はたたんで、× と ✓ の数を出す（2026-12-13）", () => {
    wrap(<RandomizationPanel rand={before(false)} subject={subject} firstReauth />)
    expect(screen.getByTestId("randomize-open")).toHaveProperty("disabled", true)
    const toggle = screen.getByTestId("randomization-checks-toggle")
    expect(toggle.getAttribute("aria-expanded")).toBe("false")
    expect(screen.getByTestId("randomization-checks-ng").textContent).toBe("1")
    expect(screen.getByTestId("randomization-checks-ok").textContent).toBe("1")
    expect(screen.queryByTestId("randomization-checks-all-ok")).toBeNull()
    const hidden = (id: string) => screen.getByTestId(id).closest("[aria-hidden='true']") !== null
    expect(hidden("randomization-checks")).toBe(true) // たたんでいる間は見えない
    expect(hidden("randomization-factor-values")).toBe(true)
    fireEvent.click(toggle)
    expect(toggle.getAttribute("aria-expanded")).toBe("true")
    expect(hidden("randomization-checks")).toBe(false)
    expect(hidden("randomization-factor-values")).toBe(false)
    expect(within(screen.getByTestId("randomization-checks")).getByText("randomization.card.open_form").closest("a")?.getAttribute("href")).toContain("/forms/ie")
  })

  it("群ごとの割付（DS-09 決定 22）: 症例の割付の名前を出す。割付が 1 つの試験では出さない", () => {
    const { unmount } = wrap(<RandomizationPanel rand={{ ...before(true), design: "割付 RB（群 B（パート B））", cohort: "B（パート B）" }} subject={subject} firstReauth />)
    expect(screen.getByTestId("randomization-design").textContent).toBe("割付 RB（群 B（パート B））")
    expect(screen.queryByTestId("randomization-none")).toBeNull()
    unmount()
    wrap(<RandomizationPanel rand={before(true)} subject={subject} firstReauth />)
    expect(screen.queryByTestId("randomization-design")).toBeNull()
  })

  it("割付のない群の症例には「割付なし」と決まった群を出し、前提条件も割り付けるボタンも出さない", () => {
    const none: RandomizationInfo = {
      ...before(true), method: null, cohort: "A（パート A）", unrandomized: { fixed_arm: "XA XY-123 群（パート A）" }, readiness: null,
      can: { allocate: false, unblind: false },
    }
    const { unmount } = wrap(<RandomizationPanel rand={none} subject={subject} firstReauth />)
    const box = screen.getByTestId("randomization-none")
    expect(box.textContent).toContain("randomization.card.no_randomization")
    expect(box.textContent).toContain("randomization.card.fixed_arm")
    expect(screen.queryByTestId("randomize-open")).toBeNull()
    expect(screen.queryByTestId("randomization-checks-toggle")).toBeNull()
    unmount()
    wrap(<RandomizationPanel rand={{ ...none, unrandomized: { fixed_arm: null } }} subject={subject} firstReauth />)
    expect(screen.getByTestId("randomization-none").textContent).toContain("randomization.card.no_fixed_arm")
  })

  it("前提をすべて満たせば、たたんだまま「すべて ✓」を出す", () => {
    wrap(<RandomizationPanel rand={before(true)} subject={subject} firstReauth />)
    expect(screen.getByTestId("randomization-checks-all-ok")).toBeTruthy()
    expect(screen.queryByTestId("randomization-checks-ng")).toBeNull()
    expect(screen.getByTestId("randomization-checks-toggle").getAttribute("aria-expanded")).toBe("false")
  })

  it("確認のダイアログで割り付ける（パスワードは求めない）", async () => {
    wrap(<RandomizationPanel rand={before(true)} subject={subject} firstReauth />)
    fireEvent.click(screen.getByTestId("randomize-open"))
    expect(await screen.findByTestId("randomize-confirm-factors")).toBeTruthy()
    expect(screen.queryByLabelText(/password/)).toBeNull()
    fireEvent.click(screen.getByTestId("randomize-submit"))
    expect(post).toHaveBeenCalledWith("/studies/1/subjects/2/randomize", {}, expect.anything())
  })

  it("割付後は割付番号と割付時の因子を出し、群は出さない。サーバの誤りを出す", () => {
    pageProps.errors = { randomize: "この症例は割付済みです。" }
    wrap(<RandomizationPanel rand={after} subject={{ ...subject, status: "randomized" }} firstReauth />)
    expect(screen.getByText("R0001")).toBeTruthy()
    expect(screen.getByTestId("randomize-error").textContent).toContain("割付済み")
    expect(screen.queryByTestId("randomize-open")).toBeNull()
    expect(screen.getByTestId("unblind-open")).toBeTruthy()
  })

  it("割付後も割付の内容をたたみ、「割り付ける」の所に「割付済み」を出す。割り付けたら自動で閉じる（2026-12-15）", () => {
    pageProps.messages = { randomization: { card: { allocated_summary: "割付番号 %{no}・割付日 %{on}", allocated: "割付済み" } } }
    const { rerender } = wrap(<RandomizationPanel rand={before(true)} subject={subject} firstReauth />)
    fireEvent.click(screen.getByTestId("randomization-checks-toggle")) // 割付の前に開いておく
    expect(screen.getByTestId("randomization-checks-toggle").getAttribute("aria-expanded")).toBe("true")
    rerender(
      <MantineProvider env="test">
        <RandomizationPanel rand={after} subject={{ ...subject, status: "randomized" }} firstReauth />
      </MantineProvider>,
    )
    const toggle = screen.getByTestId("randomization-details-toggle")
    const hidden = () => screen.getByTestId("randomization-details").closest("[aria-hidden='true']") !== null
    expect(toggle.getAttribute("aria-expanded")).toBe("false")
    expect(hidden()).toBe(true) // 割付の内容はたたんでいる
    expect(screen.getByTestId("randomization-done").textContent).toBe("割付済み")
    expect(screen.getByTestId("randomization-summary").textContent).toBe("割付番号 R0001・割付日 2026-12-09")
    expect(hidden()).toBe(true)
    expect(screen.getByTestId("unblind-open").closest("[aria-hidden='true']")).toBeNull() // 緊急キーオープンはたたまない
    fireEvent.click(toggle)
    expect(toggle.getAttribute("aria-expanded")).toBe("true")
    expect(hidden()).toBe(false)
    expect(within(screen.getByTestId("randomization-details")).getByTestId("randomization-factors")).toBeTruthy()
  })
})

describe("緊急キーオープン", () => {
  const open = () => {
    wrap(<RandomizationPanel rand={after} subject={{ ...subject, status: "randomized" }} firstReauth />)
    fireEvent.click(screen.getByTestId("unblind-open"))
  }
  const fill = (password = "Correct-Horse-9-Battery") => {
    fireEvent.change(screen.getByTestId("unblind-reason"), { target: { value: "重篤な有害事象の治療方針を決めるため" } })
    fireEvent.change(screen.getByTestId("unblind-login"), { target: { value: "demo.pi" } })
    fireEvent.change(screen.getByTestId("unblind-password"), { target: { value: password } })
  }

  it("理由・ログイン ID・パスワードがそろうまで送れない。誤りは群なしで出す", async () => {
    open()
    expect(await screen.findByTestId("unblind-dialog")).toBeTruthy()
    expect(screen.getByTestId("unblind-submit")).toHaveProperty("disabled", true)
    fill("Wrong-Pass-123")
    postJson.mockResolvedValueOnce({ ok: false, code: "INVALID_CREDENTIALS", message: "パスワードが違います。", locked: false, first_reauth: true })
    fireEvent.click(screen.getByTestId("unblind-submit"))
    expect((await screen.findByTestId("unblind-error")).textContent).toContain("パスワードが違います")
    expect(screen.queryByTestId("unblind-result")).toBeNull()
    expect(postJson).toHaveBeenCalledWith(
      "/studies/1/subjects/2/emergency_unblind",
      expect.objectContaining({ reason: "重篤な有害事象の治療方針を決めるため", login: "demo.pi", password: "Wrong-Pass-123" }),
    )
  })

  it("群はダイアログにだけ出し、閉じたら消して症例の詳細を読み直す", async () => {
    open()
    fill()
    postJson.mockResolvedValueOnce({ ok: true, arms: [{ stage: 1, code: "A", name: "XY-123 群", allocation_no: "R0001" }], allocation_no: "R0001", subject_no: "11-001" })
    fireEvent.click(screen.getByTestId("unblind-submit"))
    expect((await screen.findByTestId("unblind-result")).textContent).toContain("XY-123 群")
    expect(screen.queryByTestId("unblind-all-note")).toBeNull() // 再割付のない試験は添えない
    fireEvent.click(screen.getByTestId("unblind-close"))
    await waitFor(() => expect(screen.queryByText(/XY-123 群/)).toBeNull())
    expect(reload).toHaveBeenCalled()
  })

  it("再割付（DS-09 決定 23）: すべての段を開示すると添え、段ごとの群を段の順に出す", async () => {
    pageProps.messages = { randomization: { unblind: { result_stage: "%{stage} 段目の群（割付番号 %{allocation_no}）" } } }
    wrap(<RandomizationPanel rand={{ ...after, multi_stage: true }} subject={{ ...subject, status: "randomized" }} firstReauth />)
    expect(screen.getByTestId("unblind-all-note")).toBeTruthy()
    fireEvent.click(screen.getByTestId("unblind-open"))
    fill()
    postJson.mockResolvedValueOnce({
      ok: true,
      arms: [
        { stage: 1, code: "A", name: "XY-123 群", allocation_no: "R0001" },
        { stage: 2, code: "M", name: "維持療法", allocation_no: "R0007" },
      ],
      allocation_no: "R0001",
      subject_no: "11-001",
    })
    fireEvent.click(screen.getByTestId("unblind-submit"))
    await screen.findAllByTestId("unblind-result")
    const results = screen.getAllByTestId("unblind-result").map((e) => e.textContent)
    expect(results).toEqual(["1 段目の群（割付番号 R0001）A XY-123 群", "2 段目の群（割付番号 R0007）M 維持療法"])
  })
})

describe("再割付の欄（DS-09 決定 23）", () => {
  it("2 段目の欄は段の名前を出し、対象でないときはその旨だけ（理由・前の段の群は出さない）", () => {
    pageProps.messages = {
      randomization: { card: { title_stage: "%{stage} 段目の割付（再割付）", not_target: "この症例は %{stage} 段目の割付の対象ではありません。" } },
    }
    const rand: RandomizationInfo = { ...before(false), stage: 2, method: null, target: { kind: "not_target" }, readiness: null, can: { allocate: false, unblind: false } }
    wrap(<RandomizationPanel rand={rand} subject={{ ...subject, status: "randomized" }} firstReauth />)
    expect(screen.getByText("2 段目の割付（再割付）")).toBeTruthy()
    expect(screen.getByTestId("randomization-not_target").textContent).toBe("この症例は 2 段目の割付の対象ではありません。")
    expect(screen.queryByTestId("randomize-open")).toBeNull()
  })

  it("割付の誤りは最後の段の欄だけに出す（showError）", () => {
    pageProps.errors = { randomize: "この症例は次の段の割付の対象ではありません。" }
    wrap(<RandomizationPanel rand={after} subject={{ ...subject, status: "randomized" }} firstReauth showError={false} />)
    expect(screen.queryByTestId("randomize-error")).toBeNull()
  })
})

describe("割付表", () => {
  const props: ListsProps = {
    unblinded: true,
    study: { id: 1, oid: "EX-001" },
    method: "割付表方式",
    tabs: { active: "lists", items: [{ key: "lists", label: "割付表", url: "/studies/1/randomization/lists" }] },
    lists: [],
    remaining: [],
    list_method: true,
    can_upload: true,
    urls: { preview: "/studies/1/randomization/lists/preview", create: "/studies/1/randomization/lists" },
  }

  const choose = () => {
    const file = new File(["stratum,seq,arm\nDM.SEX=M,1,A\n"], "list.csv", { type: "text/csv" })
    const input = document.querySelector('input[type="file"]') as HTMLInputElement
    fireEvent.change(input, { target: { files: [file] } })
    fireEvent.change(screen.getByTestId("list-reason"), { target: { value: "初版の割付表の登録" } })
    return file
  }

  it("確認で層ごと・群ごとの行数を見てから、確認したファイルと SHA-256 で登録する", async () => {
    wrap(<RandomizationLists {...props} />)
    expect(screen.getByTestId("list-register")).toHaveProperty("disabled", true)
    const file = choose()
    postForm.mockResolvedValueOnce({
      ok: true,
      preview: {
        file_name: "list.csv", sha256: "a".repeat(64), format: "csv", rows: 1,
        strata: [{ stratum: "DM.SEX=M", rows: 1, counts: { A: 1, B: 0 }, rand_no: false }],
        arms: [{ code: "A", name: "A 群" }, { code: "B", name: "B 群" }],
      },
    })
    fireEvent.click(screen.getByTestId("list-preview-button"))
    const preview = await screen.findByTestId("list-preview")
    expect(preview.textContent).toContain("DM.SEX=M")
    fireEvent.click(screen.getByTestId("list-register"))
    expect(post).toHaveBeenCalledWith(
      "/studies/1/randomization/lists",
      { file, reason: "初版の割付表の登録", expected_sha256: "a".repeat(64) },
      expect.objectContaining({ forceFormData: true }),
    )
  })

  it("確認の誤りは行・層ごとに出し、登録できない", async () => {
    wrap(<RandomizationLists {...props} />)
    choose()
    postForm.mockResolvedValueOnce({ ok: false, message: "ファイルに誤りがあります。", errors: [{ path: "DM.SEX=X", message: "水準 X は…" }] })
    fireEvent.click(screen.getByTestId("list-preview-button"))
    expect((await screen.findByTestId("list-error")).textContent).toContain("DM.SEX=X")
    expect(screen.getByTestId("list-register")).toHaveProperty("disabled", true)
  })

  it("割付表方式でない試験では登録の欄を出さない", () => {
    wrap(<RandomizationLists {...props} list_method={false} />)
    expect(screen.getByTestId("not-list")).toBeTruthy()
    expect(screen.queryByTestId("list-file")).toBeNull()
  })
})

describe("非盲検の画面の割付の選択（DS-09 決定 22）", () => {
  const items = [
    { key: "allocations", label: "割付の一覧", url: "/studies/1/randomization/allocations?rand=RB" },
    { key: "lists", label: "割付表", url: "/studies/1/randomization/lists?rand=RB" },
  ]

  beforeEach(() => visit.mockClear())

  it("割付が 2 つ以上なら上に割付を選ぶ欄を出し、選ぶとその割付の同じタブを開く", () => {
    const rands = {
      active: "RB",
      items: [
        { id: "RB", label: "割付 RB（群 B）", url: "/studies/1/randomization/allocations?rand=RB" },
        { id: "RC", label: "割付 RC（群 C）", url: "/studies/1/randomization/allocations?rand=RC" },
      ],
    }
    wrap(<UnblindedTabs tabs={{ active: "allocations", items, rands }} />)
    const select = screen.getByTestId("rand-select")
    expect(select.textContent).toContain("割付 RB（群 B）")
    expect(select.textContent).toContain("割付 RC（群 C）")
    fireEvent.click(within(select).getByLabelText("割付 RC（群 C）"))
    expect(visit).toHaveBeenCalledWith("/studies/1/randomization/allocations?rand=RC")
    visit.mockClear()
    fireEvent.click(within(select).getByLabelText("割付 RB（群 B）"))
    expect(visit).not.toHaveBeenCalled() // 今の割付を選び直しても開き直さない
  })

  it("割付が 1 つなら割付を選ぶ欄を出さない", () => {
    wrap(<UnblindedTabs tabs={{ active: "allocations", items, rands: null }} />)
    expect(screen.queryByTestId("rand-select")).toBeNull()
    expect(screen.getByTestId("rand-tab-lists")).toBeTruthy()
  })
})
