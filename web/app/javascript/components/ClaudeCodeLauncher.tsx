// サイドバーの「Claude Code を開く」（ユーザーの決定 2026-12-12・23）。PC に準備した起動用プログラム（edc-claude://open。tools/claude_launcher）で、
// 選んだ作業フォルダに、この環境の MCP だけをつないだ Claude Code を開く。準備のない PC のために、Claude Code の deep link
// （claude-cli://open。MCP は選べない）でも開けるようにしておく。どちらも利用者の PC の新しいターミナルに Claude Code を開く。Claude Code は EDC の外で、本人の MCP の接続（OAuth）で EDC を使う（個人のアカウント・別ウィンドウ）。
//   - 依頼文（q）は渡さない（ユーザーの決定。症例のデータを URL に載せないことにもなる）
//   - 押すたびに窓を出し、作業フォルダ（任意。空ならホーム）を確かめてから開く（試験ごとにフォルダを分ける運用があるため。ユーザーの決定）
//   - 窓には前回のフォルダを入れておく。試験の画面（/studies/:id/…）では、その試験で前回使ったフォルダを先に使う。
//     どちらもこの PC のブラウザ（localStorage）に置き、DB は変えない（フォルダは PC ごとに違うため）
//   - フォルダは Claude Code が受け付ける形（絶対パス。UNC・「..」・制御文字は Claude Code も拒む）を先に確かめる
//   - 出すのは AI の下書きを作れる人（spec.define か query.draft。試験の画面ではその試験で）だけ（ユーザーの決定。MCP と同じ規則。サーバが決める）
import { ActionIcon, Button, Group, Modal, Stack, Text, TextInput, Tooltip } from "@mantine/core"
import { IconTerminal2 } from "@tabler/icons-react"
import { useState, type MouseEvent } from "react"
import McpServerInfo from "@/components/McpServerInfo"
import type { Translate } from "@/lib/i18n"
import type { McpServer } from "@/types"

export const STORAGE_CWD = "edc.claudeCode.cwd"
export const studyStorageKey = (studyId: string) => `${STORAGE_CWD}.study.${studyId}`

// 起動用プログラムのリンク。渡すのは環境の名前とフォルダだけ（つなぐ先の URL は PC に準備したファイルにある）
export function launcherUrl(name: string, cwd: string): string {
  const folder = cwd.trim()
  return `edc-claude://open?mcp=${encodeURIComponent(name)}${folder === "" ? "" : `&cwd=${encodeURIComponent(folder)}`}`
}

export function claudeCodeUrl(cwd: string): string {
  const folder = cwd.trim()
  return folder === "" ? "claude-cli://open" : `claude-cli://open?cwd=${encodeURIComponent(folder)}`
}

// 空（ホーム）か、絶対パス（C:\… C:/… /…）。ネットワークのパス（\\… //…）、「..」の区切り、制御文字・見えない文字・双方向の制御文字は不可
export function validFolder(cwd: string): boolean {
  const folder = cwd.trim()
  if (folder === "") return true
  if (/[\u0000-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]/.test(folder)) return false
  if (/^[\\/]{2}/.test(folder)) return false
  if (folder.split(/[\\/]/).includes("..")) return false
  return /^[A-Za-z]:[\\/]/.test(folder) || folder.startsWith("/")
}

// 試験の画面なら試験の ID（URL の /studies/:id）。localStorage は接続先（ホストとポート）ごとなので、環境の違う同じ ID とは混ざらない
export function currentStudyId(pathname: string): string | null {
  return /^\/studies\/(\d+)(?:\/|$)/.exec(pathname)?.[1] ?? null
}

// プライベートモードなどで localStorage が使えないときは覚えないだけ（開くことはできる）
function readStorage(key: string): string | null {
  try {
    return window.localStorage.getItem(key)
  } catch {
    return null
  }
}

function writeStorage(key: string, value: string) {
  try {
    window.localStorage.setItem(key, value)
  } catch {
    // 覚えられないだけ
  }
}

// compact: サイドバーをアイコンの列にたたんだとき（段階 24-2）。アイコンだけのボタンにし、名前はマウスを重ねて出す
export default function ClaudeCodeLauncher({ t, mcpServer, compact = false }: { t: Translate; mcpServer?: McpServer | null; compact?: boolean }) {
  const [opened, setOpened] = useState(false)
  const [cwd, setCwd] = useState("")
  const [invalid, setInvalid] = useState(false)
  const [studyId, setStudyId] = useState<string | null>(null)

  const show = () => {
    const id = currentStudyId(window.location.pathname)
    setStudyId(id)
    setCwd((id && readStorage(studyStorageKey(id))) ?? readStorage(STORAGE_CWD) ?? "")
    setInvalid(false)
    setOpened(true)
  }

  // 開く（リンクの既定の動作でブラウザが Claude Code に渡す）。受け付けない形なら止めて誤りを出す
  const onOpen = (event: MouseEvent<HTMLAnchorElement>) => {
    if (!validFolder(cwd)) {
      event.preventDefault()
      setInvalid(true)
      return
    }
    const folder = cwd.trim()
    writeStorage(STORAGE_CWD, folder)
    if (studyId) writeStorage(studyStorageKey(studyId), folder)
    setOpened(false)
  }

  return (
    <>
      {compact ? (
        <Tooltip label={t("claude_code.open")} position="right" withArrow>
          <ActionIcon variant="light" size="lg" onClick={show} aria-label={t("claude_code.open")} data-testid="claude-code" mx="auto" display="flex">
            <IconTerminal2 size={18} />
          </ActionIcon>
        </Tooltip>
      ) : (
        <Button
          variant="light"
          size="sm"
          fullWidth
          justify="flex-start"
          leftSection={<IconTerminal2 size={16} />}
          onClick={show}
          data-testid="claude-code"
        >
          {t("claude_code.open")}
        </Button>
      )}

      <Modal opened={opened} onClose={() => setOpened(false)} title={t("claude_code.title")} size="lg">
        <Stack gap="sm">
          <Text size="sm">{t("claude_code.intro")}</Text>
          <McpServerInfo server={mcpServer} t={t} />
          <Text size="sm" c="dimmed">
            {t("claude_code.browser")}
          </Text>
          <TextInput
            label={t("claude_code.folder")}
            description={t(studyId ? "claude_code.folder_help_study" : "claude_code.folder_help")}
            placeholder="C:\Users\name\work"
            value={cwd}
            onChange={(e) => {
              setCwd(e.currentTarget.value)
              setInvalid(false)
            }}
            error={invalid ? t("claude_code.folder_invalid") : undefined}
            data-autofocus
          />
          <Group justify="flex-end" gap="sm">
            <Button variant="default" onClick={() => setOpened(false)}>
              {t("common.cancel")}
            </Button>
            {mcpServer && (
              <Button component="a" variant="subtle" href={claudeCodeUrl(cwd)} onClick={onOpen}>
                {t("claude_code.launch_plain")}
              </Button>
            )}
            <Button component="a" href={mcpServer ? launcherUrl(mcpServer.name, cwd) : claudeCodeUrl(cwd)} onClick={onOpen} leftSection={<IconTerminal2 size={16} />}>
              {t("claude_code.launch")}
            </Button>
          </Group>
        </Stack>
      </Modal>
    </>
  )
}
