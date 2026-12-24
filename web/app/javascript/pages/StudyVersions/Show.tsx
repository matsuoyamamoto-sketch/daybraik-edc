// 試験定義の版の詳細（DS-03 11 章）とビューアー（決定 7）。タブ: 版の情報（UAT 展開 DS-11 4 章・適用時の警告）・概要・フォーム・
// コードリスト・チェック・変更点（読める差分）・AI の変更とレビュー（要素ごとのレビューと差し戻し。DS-03 8.3）。
// 開いているタブは URL の # に残す（再読み込み・リンクで同じタブを開く）。レビューの後の移動では、開くタブを ?tab=、開く要素を
// ?element= で受け取り、# に直す。最新の下書きの改訂では、spec.define を持つ人が行の「編集」から決定 3 の範囲を直せる（画面編集。
// 決定 10。右のパネルで「編集中」にため、上の帯の「変更を確かめる」の窓で適用する）。右上の「出力」から CRF 仕様書（Excel）・
// CRF 見本・aCRF（CDASH）・spec YAML を出す（DS-03 決定 11。2026-12-13 のユーザーの選択）
import { useForm } from "@inertiajs/react"
import { Alert, Badge, Button, Card, Code, Drawer, Group, Menu, Stack, Tabs, Text, Textarea, Title } from "@mantine/core"
import { modals } from "@mantine/modals"
import { notifications } from "@mantine/notifications"
import { IconChevronDown, IconDownload, IconFileCode, IconFileSpreadsheet, IconFileText, IconFileTypePdf } from "@tabler/icons-react"
import { useEffect, useMemo, useState, type FormEvent } from "react"
import InfoTable from "@/components/InfoTable"
import CrfSampleModal, { downloadPdf, type CrfForms } from "@/components/spec/CrfSampleModal"
import MessageList, { type SpecMessage } from "@/components/MessageList"
import PageHeader from "@/components/PageHeader"
import SpecAiChanges from "@/components/spec/SpecAiChanges"
import SpecChanges from "@/components/spec/SpecChanges"
import SpecChecks from "@/components/spec/SpecChecks"
import SpecCodelists from "@/components/spec/SpecCodelists"
import SpecEditConfirm from "@/components/spec/SpecEditConfirm"
import SpecEditPanel, { type EditTarget } from "@/components/spec/SpecEditPanel"
import SpecForms from "@/components/spec/SpecForms"
import SpecOverview from "@/components/spec/SpecOverview"
import { useT } from "@/lib/i18n"
import { SpecEditContext, useSpecEdits, type EditContextValue } from "@/lib/specEdits"
import type { ElementList, SpecEditProps, SpecReview, SpecView } from "@/types/spec_view"
import { SIDE_PANEL_STYLES } from "@/layout/shell"

const VIEWER_TABS = ["info", "overview", "forms", "codelists", "checks", "changes", "elements"] as const
type ViewerTab = (typeof VIEWER_TABS)[number]

export function tabFromHash(hash: string): ViewerTab {
  const key = hash.replace(/^#/, "")
  return (VIEWER_TABS as readonly string[]).includes(key) ? (key as ViewerTab) : "info"
}

// 開くタブ: # があればそれ、なければ ?tab=（レビューの記録の後の移動。サーバの移動では # が届かないため）
function initialTab(location: { hash: string; search: string }): ViewerTab {
  if (location.hash) return tabFromHash(location.hash)
  return tabFromHash(new URLSearchParams(location.search).get("tab") ?? "")
}

type Props = {
  study: { id: number; oid: string }
  version: {
    label: string
    kind: string
    created_at: string
    created_by: string | null
    channel: string
    change_reason: string
    source_documents: string
    based_on: string
    json_sha256: string
    warnings: SpecMessage[]
  }
  changes_title: string
  has_base: boolean
  viewer: SpecView
  elements: ElementList
  review: SpecReview | null
  open_element: string | null
  deploy: { hint: string; submit: string; url: string; blocked: string | null } | null
  edit: SpecEditProps | null
  urls: { export: string; versions: string; preview: string; crf_spec: string; crf_sample: string }
  crf_forms: CrfForms
}

// 画面編集の「編集中」の帯: 件数と「変更を確かめる」・「すべて取り消す」。別の改訂を基にした直しは適用できない（取り消すだけ）
function EditBar({ edit, state, onCheck }: { edit: SpecEditProps; state: ReturnType<typeof useSpecEdits>; onCheck: () => void }) {
  const t = useT()
  if (state.count === 0) return null
  const discard = () =>
    modals.openConfirmModal({
      title: t("study_build.edit.discard"),
      children: <Text size="sm">{t("study_build.edit.discard_confirm")}</Text>,
      labels: { confirm: t("study_build.edit.discard"), cancel: t("study_build.edit.cancel") },
      confirmProps: { color: "red", "data-testid": "edit-discard-ok" } as Record<string, string>,
      onConfirm: state.clear,
    })
  return (
    <Alert color={state.stale ? "orange" : "yellow"} variant="light" data-testid="edit-bar">
      <Group justify="space-between" gap="sm">
        <Text size="sm">
          {state.stale
            ? t("study_build.edit.bar_stale", { count: state.count, base: `r${state.baseRevision}`, latest: `r${edit.revision}` })
            : t("study_build.edit.bar", { count: state.count })}
        </Text>
        <Group gap="xs">
          {!state.stale && (
            <Button size="xs" onClick={onCheck} data-testid="edit-check">
              {t("study_build.edit.check")}
            </Button>
          )}
          <Button size="xs" variant="default" color="red" onClick={discard} data-testid="edit-discard">
            {t("study_build.edit.discard")}
          </Button>
        </Group>
      </Group>
    </Alert>
  )
}

function DeployUat({ deploy }: { deploy: NonNullable<Props["deploy"]> }) {
  const t = useT()
  const form = useForm({ note: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(deploy.url, { preserveScroll: true, preserveState: true })
  }
  return (
    <Card withBorder padding="lg" maw={960}>
      <form onSubmit={submit}>
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("release.deploy_uat.title")}
          </Title>
          <Text size="sm" c="dimmed">
            {deploy.hint}
          </Text>
          {deploy.blocked && (
            <Alert color="orange" variant="light" data-testid="deploy-blocked">
              {deploy.blocked}
            </Alert>
          )}
          <Textarea
            label={t("release.deploy_uat.note")}
            required
            minLength={5}
            maxLength={1000}
            autosize
            minRows={2}
            value={form.data.note}
            onChange={(e) => form.setData("note", e.currentTarget.value)}
          />
          <div>
            <Button type="submit" loading={form.processing} disabled={!!deploy.blocked} data-testid="deploy-submit">
              {deploy.submit}
            </Button>
          </div>
        </Stack>
      </form>
    </Card>
  )
}

export default function StudyVersionsShow({
  study,
  version,
  changes_title,
  has_base,
  viewer,
  elements,
  review,
  open_element,
  deploy,
  edit,
  urls,
  crf_forms,
}: Props) {
  const t = useT()
  const [sampleOpen, setSampleOpen] = useState(false)
  // CRF 仕様書（PDF・提出用。Excel をサーバの LibreOffice で PDF にする）: 作る間は知らせを出し、終わったら結果に替える
  const specPdf = async () => {
    const id = "crf-spec-pdf"
    notifications.show({ id, loading: true, message: t("study_build.output.working"), autoClose: false, withCloseButton: false })
    const failure = await downloadPdf(`${urls.crf_spec}?out=pdf`, "crf_spec.pdf", (status) => t("study_build.output.failed", { status }))
    notifications.update({
      id,
      loading: false,
      color: failure ? "red" : "teal",
      message: failure ?? t("study_build.output.pdf_done"),
      autoClose: failure ? false : 4000,
      withCloseButton: true,
    })
  }
  const editState = useSpecEdits(edit)
  const [editTarget, setEditTarget] = useState<EditTarget | null>(null)
  const [confirming, setConfirming] = useState(false)
  const editContext = useMemo<EditContextValue>(
    () => ({
      enabled: !!edit && !editState.stale,
      pending: (key) => key in editState.edits,
      open: (key, name) => setEditTarget({ key, name }),
    }),
    [edit, editState.stale, editState.edits],
  )
  const [tab, setTab] = useState<ViewerTab>(() => initialTab(window.location))
  // Inertia の履歴の状態は残す。?tab= は # に直し、?element=（開いた要素）は消す
  const remember = (next: ViewerTab) => {
    const params = new URLSearchParams(window.location.search)
    params.delete("tab")
    params.delete("element")
    const search = params.toString() ? `?${params}` : ""
    window.history.replaceState(window.history.state, "", `${window.location.pathname}${search}#${next}`)
  }
  const change = (value: string | null) => {
    const next = tabFromHash(value ?? "")
    setTab(next)
    remember(next)
  }
  useEffect(() => {
    const params = new URLSearchParams(window.location.search)
    if (params.has("tab") || params.has("element")) remember(tab)
  }, [])
  const unreviewed = elements.counts.unreviewed
  // 差し戻しで作る次の改訂の名前（下書きの改訂 rN の次）
  const nextLabel = /^r\d+$/.test(version.label) ? `r${Number(version.label.slice(1)) + 1}` : ""
  return (
    <SpecEditContext.Provider value={editContext}>
      <Stack gap="lg">
        <PageHeader
          title={t("study_build.version.title", {
            oid: study.oid,
            label: version.label,
          })}
          actions={
            <Menu position="bottom-end" shadow="md" width={260}>
              <Menu.Target>
                <Button
                  variant="default"
                  leftSection={<IconDownload size={16} />}
                  rightSection={<IconChevronDown size={14} />}
                  data-testid="output-menu"
                >
                  {t("study_build.output.menu")}
                </Button>
              </Menu.Target>
              <Menu.Dropdown>
                <Menu.Item
                  component="a"
                  href={urls.crf_spec}
                  leftSection={<IconFileSpreadsheet size={16} />}
                  data-testid="output-crf-spec"
                >
                  {t("study_build.output.crf_spec")}
                </Menu.Item>
                <Menu.Item leftSection={<IconFileTypePdf size={16} />} onClick={specPdf} data-testid="output-crf-spec-pdf">
                  {t("study_build.output.crf_spec_pdf")}
                </Menu.Item>
                <Menu.Item leftSection={<IconFileText size={16} />} onClick={() => setSampleOpen(true)} data-testid="output-crf-sample">
                  {t("study_build.output.crf_sample")}
                </Menu.Item>
                <Menu.Item component="a" href={urls.export} leftSection={<IconFileCode size={16} />} data-testid="output-yaml">
                  {t("study_build.version.export")}
                </Menu.Item>
              </Menu.Dropdown>
            </Menu>
          }
        />
        <CrfSampleModal opened={sampleOpen} onClose={() => setSampleOpen(false)} url={urls.crf_sample} forms={crf_forms} />
        {edit && <EditBar edit={edit} state={editState} onCheck={() => setConfirming(true)} />}
        <Tabs value={tab} onChange={change} keepMounted={false}>
          <Tabs.List mb="md">
            {VIEWER_TABS.map((key) => (
              <Tabs.Tab
                key={key}
                value={key}
                data-testid={`viewer-tab-${key}`}
                rightSection={
                  key === "changes" && viewer.changes.length > 0 ? (
                    <Badge size="xs" variant="light" circle>
                      {viewer.changes.length}
                    </Badge>
                  ) : key === "elements" && unreviewed > 0 ? (
                    <Badge size="xs" color="orange" variant="light" circle>
                      {unreviewed}
                    </Badge>
                  ) : undefined
                }
              >
                {t(`study_build.viewer.tabs.${key}`)}
              </Tabs.Tab>
            ))}
          </Tabs.List>
          <Tabs.Panel value="info">
            <Stack gap="lg">
              <Card withBorder padding="lg" maw={960}>
                <InfoTable
                  rows={[
                    {
                      label: t("study_build.versions.kind"),
                      value: version.kind,
                    },
                    {
                      label: t("study_build.versions.created_at"),
                      value: version.created_at,
                    },
                    {
                      label: t("study_build.versions.created_by"),
                      value: version.created_by,
                    },
                    {
                      label: t("study_build.versions.channel"),
                      value: version.channel,
                    },
                    {
                      label: t("study_build.versions.change_reason"),
                      value: <Text style={{ whiteSpace: "pre-wrap" }}>{version.change_reason}</Text>,
                    },
                    {
                      label: t("study_build.version.source_documents"),
                      value: version.source_documents,
                    },
                    {
                      label: t("study_build.version.based_on"),
                      value: version.based_on,
                    },
                    {
                      label: "json_sha256",
                      value: <Code>{version.json_sha256}</Code>,
                    },
                  ]}
                />
              </Card>
              {deploy && <DeployUat deploy={deploy} />}
              <MessageList tone="warning" title={t("study_build.version.warnings")} messages={version.warnings} />
            </Stack>
          </Tabs.Panel>
          <Tabs.Panel value="overview">
            <SpecOverview view={viewer} />
          </Tabs.Panel>
          <Tabs.Panel value="forms">
            <Stack gap="sm">
              <Text size="sm" c="dimmed">
                {t("study_build.viewer.readable_hint")}
              </Text>
              <SpecForms forms={viewer.forms} subjects={viewer.subjects} previewUrl={urls.preview} />
            </Stack>
          </Tabs.Panel>
          <Tabs.Panel value="codelists">
            <SpecCodelists codelists={viewer.codelists} forms={viewer.forms} />
          </Tabs.Panel>
          <Tabs.Panel value="checks">
            <Stack gap="sm">
              <Text size="sm" c="dimmed">
                {t("study_build.viewer.readable_hint")}
              </Text>
              <SpecChecks checks={viewer.checks} forms={viewer.forms} />
            </Stack>
          </Tabs.Panel>
          <Tabs.Panel value="changes">
            <SpecChanges title={changes_title} changes={viewer.changes} hasBase={has_base} />
          </Tabs.Panel>
          <Tabs.Panel value="elements">
            <SpecAiChanges list={elements} review={review} openElement={open_element} nextLabel={nextLabel} />
          </Tabs.Panel>
        </Tabs>
        {edit && (
          <>
            <Drawer
              opened={editTarget !== null}
              onClose={() => setEditTarget(null)}
              position="right"
              size={560}
              withOverlay={false}
              lockScroll={false}
              trapFocus={false}
              closeOnClickOutside={false}
              title={editTarget ? t("study_build.edit.panel_title", { name: editTarget.name }) : ""}
              styles={SIDE_PANEL_STYLES}
              shadow="xl"
            >
              {editTarget && (
                <SpecEditPanel
                  target={editTarget}
                  values={edit.values}
                  pending={editState.edits[editTarget.key]}
                  onPut={(attrs) => {
                    editState.put(editTarget.key, attrs)
                    setEditTarget(null)
                  }}
                  onClose={() => setEditTarget(null)}
                />
              )}
            </Drawer>
            <SpecEditConfirm opened={confirming} onClose={() => setConfirming(false)} edit={edit} edits={editState.edits} tab={tab} />
          </>
        )}
      </Stack>
    </SpecEditContext.Provider>
  )
}
