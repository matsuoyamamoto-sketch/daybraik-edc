// 版の「出力」→「CRF 見本・aCRF…」の窓（DS-03 決定 11、DS-12 11 章。2026-12-13 のユーザーの選択）: 種類（CRF 見本・aCRF（CDASH の変数））・
// 形式（HTML は新しいタブで開く、PDF はサーバで作ってダウンロード）・言語・フォーム（すべて／選ぶ）を選んで出す。
// SDTM の注釈の aCRF は出さない（SDTM は別のシステムで扱う）。forms にある種類だけを出す（施設に限った付与の人は CRF 見本だけ。
// 種類が 1 つなら種類の切り替えは出さない）
import { Alert, Button, Group, Modal, MultiSelect, Radio, SegmentedControl, Stack, Text } from "@mantine/core"
import { useState } from "react"
import { useT } from "@/lib/i18n"

type CrfKind = "blank" | "cdash"
export type CrfForms = Partial<Record<CrfKind, { oid: string; name: string }[]>>
type Format = "html" | "pdf"

// 出力の URL（forms[] を省けばすべてのフォーム）
export function crfSampleUrl(base: string, kind: CrfKind, lang: string, format: Format, forms: string[] | null): string {
  const params = new URLSearchParams({ kind, lang, out: format })
  for (const oid of forms ?? []) params.append("forms[]", oid)
  return `${base}?${params}`
}

// Content-Disposition のファイル名（filename*=UTF-8'' を先に使う）
// サーバが作る PDF を読み込んでダウンロードする。失敗はサーバの理由の文（短いとき）か、状態の番号を入れた文を返す（成功は null）。
// CRF 見本・aCRF の窓と、版の「出力」の CRF 仕様書（PDF）が使う
export async function downloadPdf(target: string, fallback: string, failed: (status: number | string) => string): Promise<string | null> {
  try {
    const res = await fetch(target, { credentials: "same-origin" })
    if (!res.ok) {
      const text = (await res.text()).trim()
      return text && text.length < 300 ? text : failed(res.status)
    }
    const blob = await res.blob()
    const link = document.createElement("a")
    link.href = URL.createObjectURL(blob)
    link.download = downloadName(res.headers.get("Content-Disposition"), fallback)
    document.body.appendChild(link)
    link.click()
    link.remove()
    setTimeout(() => URL.revokeObjectURL(link.href), 10_000)
    return null
  } catch {
    return failed("-")
  }
}

export function downloadName(header: string | null, fallback: string): string {
  if (!header) return fallback
  const star = /filename\*=UTF-8''([^;]+)/i.exec(header)
  if (star) return decodeURIComponent(star[1])
  const plain = /filename="([^"]+)"/i.exec(header)
  return plain ? plain[1] : fallback
}

export default function CrfSampleModal({
  opened,
  onClose,
  url,
  forms,
}: {
  opened: boolean
  onClose: () => void
  url: string
  forms: CrfForms
}) {
  const t = useT()
  const [kind, setKind] = useState<CrfKind>("blank")
  const [format, setFormat] = useState<Format>("html")
  const [lang, setLang] = useState("ja")
  const [scope, setScope] = useState<"all" | "pick">("all")
  const [picked, setPicked] = useState<string[]>([])
  const [working, setWorking] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const kinds = (["blank", "cdash"] as const).filter((k) => forms[k])
  const choices = forms[kind] ?? []
  // 種類を替えたら、その種類で選べないフォーム（見本では使用終了）を外す
  const chosen = picked.filter((oid) => choices.some((f) => f.oid === oid))
  const missing = scope === "pick" && chosen.length === 0

  const submit = async () => {
    setError(null)
    const target = crfSampleUrl(url, kind, lang, format, scope === "pick" ? chosen : null)
    if (format === "html") {
      window.open(target, "_blank", "noopener")
      onClose()
      return
    }
    setWorking(true)
    const failure = await downloadPdf(target, "crf.pdf", (status) => t("study_build.output.failed", { status }))
    setWorking(false)
    if (failure) setError(failure)
    else onClose()
  }

  return (
    <Modal opened={opened} onClose={onClose} title={t("study_build.output.title")} size="lg" data-testid="crf-sample-modal">
      <Stack gap="md">
        <Stack gap={4}>
          <Text size="sm" fw={600}>
            {t("study_build.output.kind")}
          </Text>
          {kinds.length > 1 ? (
            <SegmentedControl
              value={kind}
              onChange={(v) => setKind(v as CrfKind)}
              data={kinds.map((k) => ({ value: k, label: t(`study_build.output.kinds.${k}`) }))}
              data-testid="crf-kind"
            />
          ) : (
            <Text size="sm" data-testid="crf-kind-only">
              {t(`study_build.output.kinds.${kind}`)}
            </Text>
          )}
          <Text size="xs" c="dimmed">
            {t(`study_build.output.kind_notes.${kind}`)}
          </Text>
        </Stack>
        <Group grow align="flex-start">
          <Stack gap={4}>
            <Text size="sm" fw={600}>
              {t("study_build.output.format")}
            </Text>
            <SegmentedControl
              value={format}
              onChange={(v) => setFormat(v as Format)}
              data={(["html", "pdf"] as const).map((f) => ({ value: f, label: t(`study_build.output.formats.${f}`) }))}
              data-testid="crf-format"
            />
          </Stack>
          <Stack gap={4}>
            <Text size="sm" fw={600}>
              {t("study_build.output.lang")}
            </Text>
            <SegmentedControl
              value={lang}
              onChange={setLang}
              data={["ja", "en"].map((l) => ({ value: l, label: t(`study_build.output.langs.${l}`) }))}
              data-testid="crf-lang"
            />
          </Stack>
        </Group>
        <Stack gap={6}>
          <Text size="sm" fw={600}>
            {t("study_build.output.forms")}
          </Text>
          <Radio.Group value={scope} onChange={(v) => setScope(v as "all" | "pick")}>
            <Group gap="lg">
              <Radio value="all" label={t("study_build.output.forms_all", { count: choices.length })} data-testid="crf-forms-all" />
              <Radio value="pick" label={t("study_build.output.forms_pick")} data-testid="crf-forms-pick" />
            </Group>
          </Radio.Group>
          {scope === "pick" && (
            <MultiSelect
              data={choices.map((f) => ({ value: f.oid, label: `${f.name} (${f.oid})` }))}
              value={chosen}
              onChange={setPicked}
              placeholder={t("study_build.output.forms_placeholder")}
              searchable
              clearable
              comboboxProps={{ withinPortal: false }}
              error={missing ? t("study_build.output.forms_required") : undefined}
              data-testid="crf-forms"
            />
          )}
        </Stack>
        {error && (
          <Alert color="red" variant="light" data-testid="crf-error">
            {error}
          </Alert>
        )}
        <Group justify="flex-end">
          <Button variant="default" onClick={onClose}>
            {t("study_build.output.cancel")}
          </Button>
          <Button onClick={submit} loading={working} disabled={missing} data-testid="crf-submit">
            {working ? t("study_build.output.working") : t("study_build.output.submit")}
          </Button>
        </Group>
      </Stack>
    </Modal>
  )
}
