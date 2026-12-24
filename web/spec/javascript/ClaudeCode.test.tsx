// サイドバーの「Claude Code を開く」（ユーザーの決定 2026-12-12）を jsdom で描画する: リンクの形（この環境の MCP だけをつなぐ edc-claude://open と、
// 準備のない PC の claude-cli://open。渡すのは環境の名前と作業フォルダだけ・依頼文は渡さない）、作業フォルダの検査（Claude Code が拒む形を先に止める）、押すたびに窓で作業フォルダを確かめる、
// 前回のフォルダを入れておく（試験の画面ではその試験で前回使ったフォルダを先に使う）
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen } from "@testing-library/react"
import { beforeEach, describe, expect, it } from "vitest"
import ClaudeCodeLauncher, {
  STORAGE_CWD,
  claudeCodeUrl,
  currentStudyId,
  launcherUrl,
  studyStorageKey,
  validFolder,
} from "@/components/ClaudeCodeLauncher"
import { translate, type Translate } from "@/lib/i18n"

const messages = {
  common: { cancel: "キャンセル" },
  claude_code: {
    open: "Claude Code を開く",
    title: "Claude Code を開く（窓）",
    intro: "説明",
    browser: "ブラウザの確認",
    folder: "作業フォルダ（任意）",
    folder_help: "前回のフォルダ",
    folder_help_study: "この試験で前回使ったフォルダ",
    folder_invalid: "絶対パスで入れてください",
    launch: "開く",
    launch_plain: "使わずに開く",
  },
  mcp_server: {
    title: "この環境の MCP",
    separate: "%{name} の名前で登録",
    setup_help: "この PC の準備",
    add_help: "%{name} を選んで認可",
    copy: "コピー",
    copied: "コピーしました",
  },
}
const t: Translate = (key, vars) => translate(messages, key, vars)

const server = {
  name: "edc-prod",
  url: "http://127.0.0.1:3001/mcp",
  add_command: "claude mcp add --transport http --scope local --client-id claude-code edc-prod http://127.0.0.1:3001/mcp",
  setup_command: "powershell -ExecutionPolicy Bypass -File .\\install.ps1 -Name edc-prod -Url http://127.0.0.1:3001/mcp",
}

const wrap = (mcpServer: typeof server | null = null) =>
  render(
    <MantineProvider env="test">
      <ClaudeCodeLauncher t={t} mcpServer={mcpServer} />
    </MantineProvider>,
  )

// リンクを押したときにブラウザが移るか（jsdom は移らないので、既定の動作が止められたかだけを見る）
function click(element: HTMLElement): boolean {
  const event = new MouseEvent("click", { bubbles: true, cancelable: true })
  act(() => {
    element.dispatchEvent(event)
  })
  return !event.defaultPrevented
}

const showDialog = () => fireEvent.click(screen.getByRole("button", { name: "Claude Code を開く" }))
const folderInput = () => screen.getByRole("textbox", { name: /作業フォルダ/ }) as HTMLInputElement
const openLink = () => screen.getByRole("link", { name: "開く" })

beforeEach(() => {
  window.localStorage.clear()
  window.history.pushState({}, "", "/")
})

describe("サイドバーをアイコンの列にたたんだとき（段階 24-2）", () => {
  it("アイコンだけのボタンで、読み上げの名前は同じ。押すと同じ窓を開く", () => {
    render(
      <MantineProvider env="test">
        <ClaudeCodeLauncher t={t} mcpServer={server} compact />
      </MantineProvider>,
    )
    const button = screen.getByRole("button", { name: "Claude Code を開く" })
    expect(button.textContent).toBe("") // 文字は出さない（名前はマウスを重ねて出す）
    fireEvent.click(button)
    expect(screen.getByTestId("mcp-server-name").textContent).toBe("edc-prod")
  })
})

describe("この環境の MCP（2026-12-13）", () => {
  it("窓に、この環境の MCP の名前・URL・登録のコマンドを出す（環境ごとに登録・認可を分ける）。渡されなければ出さない", () => {
    const { unmount } = wrap(server)
    showDialog()
    expect(screen.getByTestId("mcp-server-name").textContent).toBe("edc-prod")
    expect(screen.getByTestId("mcp-server-url").textContent).toBe("http://127.0.0.1:3001/mcp")
    expect(screen.getByTestId("mcp-server-command").textContent).toBe(server.add_command)
    expect(screen.getByTestId("mcp-server-setup").textContent).toBe(server.setup_command)
    expect(screen.getByTestId("mcp-server").textContent).toContain("edc-prod の名前で登録")
    unmount()
    wrap(null)
    showDialog()
    expect(screen.queryByTestId("mcp-server")).toBeNull()
  })
})

describe("リンクの形", () => {
  it("作業フォルダがなければ claude-cli://open、あれば cwd だけを付ける（依頼文は渡さない）", () => {
    expect(claudeCodeUrl("")).toBe("claude-cli://open")
    expect(claudeCodeUrl("  ")).toBe("claude-cli://open")
    expect(claudeCodeUrl(" C:\\Users\\name\\my work ")).toBe("claude-cli://open?cwd=C%3A%5CUsers%5Cname%5Cmy%20work")
    expect(claudeCodeUrl("/home/name")).toBe("claude-cli://open?cwd=%2Fhome%2Fname")
  })

  it("作業フォルダは空か絶対パスだけ。ネットワークのパス・「..」・制御文字・相対パスは止める", () => {
    for (const ok of ["", "C:\\Users\\name", "c:/work", "/home/name", "C:\\作業\\試験"]) expect(validFolder(ok), ok).toBe(true)
    for (const ng of ["\\\\server\\share", "//server/share", "C:\\a\\..\\b", "work", ".\\work", "C:", "C:\\a\u202eb", "C:\\a\nb"]) {
      expect(validFolder(ng), JSON.stringify(ng)).toBe(false)
    }
  })

  it("試験の画面だけ試験の ID を取る", () => {
    expect(currentStudyId("/studies/3/versions")).toBe("3")
    expect(currentStudyId("/studies/12")).toBe("12")
    expect(currentStudyId("/")).toBeNull()
    expect(currentStudyId("/studies")).toBeNull()
    expect(currentStudyId("/admin/studies/3")).toBeNull()
  })
})

describe("この環境の MCP だけをつないで開く（2026-12-23）", () => {
  it("「開く」は環境の名前と作業フォルダだけを起動用プログラムに渡す。使わない開き方も残す", () => {
    expect(launcherUrl("edc-uat", " ")).toBe("edc-claude://open?mcp=edc-uat")
    expect(launcherUrl("edc-uat", " C:\\作業 & 1 ")).toBe("edc-claude://open?mcp=edc-uat&cwd=C%3A%5C%E4%BD%9C%E6%A5%AD%20%26%201")
    wrap(server)
    showDialog()
    fireEvent.change(folderInput(), { target: { value: "C:\\work" } })
    expect(openLink().getAttribute("href")).toBe("edc-claude://open?mcp=edc-prod&cwd=C%3A%5Cwork")
    const plain = screen.getByRole("link", { name: "使わずに開く" })
    expect(plain.getAttribute("href")).toBe("claude-cli://open?cwd=C%3A%5Cwork")
    fireEvent.change(folderInput(), { target: { value: "work" } })
    expect(click(plain)).toBe(false) // 受け付けないフォルダは、どちらの開き方でも止める
    expect(click(openLink())).toBe(false)
  })
})

describe("サイドバーのボタン", () => {
  it("押すと窓を出す（ボタンはリンクではないので、押しただけでは開かない）。空欄のままならホームで開く", () => {
    wrap()
    expect(screen.queryByRole("link", { name: "Claude Code を開く" })).toBeNull()
    showDialog()
    expect(screen.getByText("ブラウザの確認")).toBeTruthy()
    expect(folderInput().value).toBe("")
    expect(openLink().getAttribute("href")).toBe("claude-cli://open")
    expect(click(openLink())).toBe(true)
    expect(window.localStorage.getItem(STORAGE_CWD)).toBe("")
  })

  it("受け付けない作業フォルダは開かずに誤りを出し、覚えない", () => {
    wrap()
    showDialog()
    fireEvent.change(folderInput(), { target: { value: "\\\\server\\share" } })
    expect(click(openLink())).toBe(false)
    expect(screen.getByText("絶対パスで入れてください")).toBeTruthy()
    expect(window.localStorage.getItem(STORAGE_CWD)).toBeNull()
  })

  it("開いたフォルダを覚え、次に押したときに入れておく（毎回窓で確かめる）", () => {
    wrap()
    showDialog()
    fireEvent.change(folderInput(), { target: { value: " C:\\work " } })
    expect(openLink().getAttribute("href")).toBe("claude-cli://open?cwd=C%3A%5Cwork")
    expect(click(openLink())).toBe(true)
    expect(window.localStorage.getItem(STORAGE_CWD)).toBe("C:\\work")

    showDialog()
    expect(folderInput().value).toBe("C:\\work")
    expect(screen.getByText("前回のフォルダ")).toBeTruthy()
  })

  it("試験の画面では、その試験で前回使ったフォルダを先に入れ、試験ごとに覚える", () => {
    window.localStorage.setItem(STORAGE_CWD, "C:\\common")
    window.localStorage.setItem(studyStorageKey("3"), "C:\\studies\\DEMO-003")
    window.history.pushState({}, "", "/studies/3/versions")
    wrap()
    showDialog()
    expect(folderInput().value).toBe("C:\\studies\\DEMO-003")
    expect(screen.getByText("この試験で前回使ったフォルダ")).toBeTruthy()
    fireEvent.click(screen.getByRole("button", { name: "キャンセル" }))

    // 覚えたフォルダのない試験では、前回のフォルダ（全体）を入れ、開いたらその試験の分として覚える
    window.history.pushState({}, "", "/studies/4/subjects")
    showDialog()
    expect(folderInput().value).toBe("C:\\common")
    fireEvent.change(folderInput(), { target: { value: "C:\\studies\\DEMO-004" } })
    click(openLink())
    expect(window.localStorage.getItem(studyStorageKey("4"))).toBe("C:\\studies\\DEMO-004")
    expect(window.localStorage.getItem(studyStorageKey("3"))).toBe("C:\\studies\\DEMO-003")
  })
})
