// 割付のシミュレーション（非盲検のタブ。DS-09 11 章、URS-RND-011。段階 22）: 版と想定（症例数・施設数・因子の水準の割合・くり返しの
// 回数・シード値）を入れて依頼し、ジョブが R で妥当性レポート（表と図）を作る。実際の割付・群は使わない。一覧は実行中なら 5 秒ごとに
// 読み直し、報告は新しいタブで開く（R の HTML。サーバが CSP でスクリプトを止める）
import { router, useForm } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, NumberInput, Select, Stack, Table, Text, Title } from "@mantine/core"
import { IconExternalLink, IconInfoCircle, IconLoader2, IconPlayerPlay, IconRefresh } from "@tabler/icons-react"
import dayjs from "dayjs"
import { type FormEvent, useEffect, useMemo } from "react"
import PageHeader from "@/components/PageHeader"
import UnblindedTabs from "@/components/randomization/UnblindedTabs"
import { RESULT_COLORS } from "@/components/randomization/results"
import { useT } from "@/lib/i18n"
import type { SimFactor, SimulationsProps, SimVersion } from "@/types/randomization"

type Percents = Record<string, Record<string, string>>

const STATUS_COLORS = { queued: "blue", done: "teal", failed: "red" } as const

// 水準に同じ割合（0.1% 単位。余りは最後の水準に）
export function equalPercents(factors: SimFactor[]): Percents {
  const out: Percents = {}
  for (const f of factors) {
    if (f.site || !f.levels?.length) continue
    const n = f.levels.length
    const each = Math.floor(1000 / n)
    out[f.item] = Object.fromEntries(f.levels.map((l, i) => [l.code, String((i === n - 1 ? 1000 - each * (n - 1) : each) / 10)]))
  }
  return out
}

// 割合の合計（0.1% 単位で足す。2 進の小数の誤差を出さない）。入力が数でなければ null
export function percentSum(values: Record<string, string> | undefined): number | null {
  let tenths = 0
  for (const v of Object.values(values ?? {})) {
    if (!/^\d{1,3}(\.\d)?$/.test(v.trim())) return null
    tenths += Math.round(Number(v) * 10)
  }
  return tenths / 10
}

const randomSeed = (max: number) => 1 + Math.floor(Math.random() * max)

export default function RandomizationSimulations(props: SimulationsProps) {
  const { tabs, versions, current_version_id, simulations, poll, defaults, limits, urls } = props
  const t = useT()
  const initial = versions.find((v) => v.id === current_version_id) ?? versions[0]
  const form = useForm({
    version_id: initial ? String(initial.id) : "",
    subjects: defaults.subjects as number | string,
    sites: defaults.sites as number | string,
    reps: defaults.reps as number | string,
    seed: defaults.seed as number | string,
    percents: equalPercents(initial?.factors ?? []),
  })
  const version: SimVersion | undefined = versions.find((v) => String(v.id) === form.data.version_id)
  const factors = version?.factors ?? []
  const sums = useMemo(
    () => Object.fromEntries(factors.map((f) => [f.item, f.site ? 100 : percentSum(form.data.percents[f.item])])),
    [factors, form.data.percents],
  )

  useEffect(() => {
    if (!poll) return
    const id = window.setInterval(() => {
      if (!document.hidden) router.reload({ only: ["simulations", "poll"] })
    }, 5000)
    return () => window.clearInterval(id)
  }, [poll])

  const chooseVersion = (value: string | null) => {
    const v = versions.find((x) => String(x.id) === value)
    form.setData((d) => ({ ...d, version_id: value ?? "", percents: equalPercents(v?.factors ?? []) }))
  }
  const setPercent = (item: string, code: string, value: number | string) =>
    form.setData("percents", { ...form.data.percents, [item]: { ...form.data.percents[item], [code]: String(value) } })

  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.transform((d) => ({
      version_id: d.version_id,
      assumptions: { subjects: d.subjects, sites: d.sites, reps: d.reps, seed: d.seed, percents: d.percents },
    }))
    form.post(urls.create, { preserveScroll: true })
  }

  return (
    <>
      <PageHeader title={t("randomization.unblinded.title")} description={t("randomization.simulations.intro")} />
      <UnblindedTabs tabs={tabs} />
      {versions.length === 0 ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />} mb="lg">
          {t("randomization.simulations.no_versions")}
        </Alert>
      ) : (
        <Card withBorder mb="lg" component="form" onSubmit={submit} data-testid="sim-form">
          <Title order={3} size="h4" mb="sm">
            {t("randomization.simulations.new")}
          </Title>
          <Stack gap="sm">
            <Group align="flex-end" gap="md">
              <Select
                label={t("randomization.simulations.version")}
                description={t("randomization.simulations.version_hint")}
                data={versions.map((v) => ({ value: String(v.id), label: `${v.label}${t("common.paren", { text: v.method })}` }))}
                value={form.data.version_id}
                onChange={chooseVersion}
                allowDeselect={false}
                w={360}
                data-testid="sim-version"
              />
            </Group>
            {version?.list ? (
              <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />} data-testid="sim-list-method">
                {t("randomization.simulations.list_method")}
              </Alert>
            ) : (
              <>
                <Group align="flex-start" gap="md">
                  <NumberInput
                    label={t("randomization.simulations.subjects")}
                    value={form.data.subjects}
                    onChange={(v) => form.setData("subjects", v)}
                    min={limits.subjects.min}
                    max={limits.subjects.max}
                    allowDecimal={false}
                    allowNegative={false}
                    w={140}
                    data-testid="sim-subjects"
                  />
                  <NumberInput
                    label={t("randomization.simulations.sites")}
                    description={t("randomization.simulations.sites_hint")}
                    value={form.data.sites}
                    onChange={(v) => form.setData("sites", v)}
                    min={limits.sites.min}
                    max={limits.sites.max}
                    allowDecimal={false}
                    allowNegative={false}
                    w={220}
                    data-testid="sim-sites"
                  />
                  <NumberInput
                    label={t("randomization.simulations.reps")}
                    value={form.data.reps}
                    onChange={(v) => form.setData("reps", v)}
                    min={limits.reps.min}
                    max={limits.reps.max}
                    step={1000}
                    allowDecimal={false}
                    allowNegative={false}
                    w={160}
                    data-testid="sim-reps"
                  />
                  <Stack gap={4}>
                    <NumberInput
                      label={t("randomization.simulations.seed")}
                      value={form.data.seed}
                      onChange={(v) => form.setData("seed", v)}
                      min={limits.seed.min}
                      max={limits.seed.max}
                      allowDecimal={false}
                      allowNegative={false}
                      w={180}
                      data-testid="sim-seed"
                    />
                    <Button
                      variant="subtle"
                      size="compact-xs"
                      leftSection={<IconRefresh size={14} />}
                      onClick={() => form.setData("seed", randomSeed(limits.seed.max))}
                      data-testid="sim-seed-new"
                    >
                      {t("randomization.simulations.seed_new")}
                    </Button>
                  </Stack>
                </Group>
                <Text size="xs" c="dimmed">
                  {t("randomization.simulations.work", { max: limits.work.toLocaleString() })}
                </Text>
                <Stack gap={4}>
                  <Text size="sm" fw={500}>
                    {t("randomization.simulations.factors")}
                  </Text>
                  {factors.length === 0 ? (
                    <Text size="sm" c="dimmed" data-testid="sim-no-factors">
                      {t("randomization.simulations.no_factors")}
                    </Text>
                  ) : (
                    <>
                      <Text size="xs" c="dimmed">
                        {t("randomization.simulations.factors_hint")}
                      </Text>
                      <Table withTableBorder w="auto" data-testid="sim-factors">
                        <Table.Tbody>
                          {factors.map((f) => (
                            <Table.Tr key={f.item}>
                              <Table.Td valign="top">
                                <Text size="sm" fw={500}>
                                  {f.label}
                                </Text>
                                <Text size="xs" c="dimmed">
                                  {f.item}
                                </Text>
                              </Table.Td>
                              <Table.Td>
                                {f.site ? (
                                  <Text size="sm" c="dimmed">
                                    {t("randomization.simulations.factor_site")}
                                  </Text>
                                ) : (
                                  <Stack gap={4}>
                                    <Group gap="sm">
                                      {(f.levels ?? []).map((l) => (
                                        <NumberInput
                                          key={l.code}
                                          label={l.label}
                                          value={form.data.percents[f.item]?.[l.code] ?? ""}
                                          onChange={(v) => setPercent(f.item, l.code, v)}
                                          min={0}
                                          max={100}
                                          step={0.1}
                                          decimalScale={1}
                                          allowNegative={false}
                                          rightSection="%"
                                          w={130}
                                          size="xs"
                                          data-testid={`sim-percent-${f.item}-${l.code}`}
                                        />
                                      ))}
                                    </Group>
                                    <Text
                                      size="xs"
                                      c={sums[f.item] === 100 ? "dimmed" : "red"}
                                      data-testid={`sim-sum-${f.item}`}
                                    >
                                      {t("randomization.simulations.sum", { sum: sums[f.item] ?? "-" })}
                                    </Text>
                                    {f.item === "SYS.SITE" && (
                                      <Text size="xs" c="dimmed">
                                        {t("randomization.simulations.site_groups")}
                                      </Text>
                                    )}
                                  </Stack>
                                )}
                              </Table.Td>
                            </Table.Tr>
                          ))}
                        </Table.Tbody>
                      </Table>
                    </>
                  )}
                </Stack>
                <Group>
                  <Button
                    type="submit"
                    color="orange"
                    leftSection={<IconPlayerPlay size={16} />}
                    loading={form.processing}
                    data-testid="sim-submit"
                  >
                    {t("randomization.simulations.submit")}
                  </Button>
                </Group>
              </>
            )}
          </Stack>
        </Card>
      )}
      {poll && (
        <Alert color="blue" variant="light" mb="sm" icon={<IconLoader2 size={16} />} data-testid="sim-polling">
          {t("randomization.simulations.polling")}
        </Alert>
      )}
      {simulations.length === 0 ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />}>
          {t("randomization.simulations.empty")}
        </Alert>
      ) : (
        <Card withBorder p={0}>
          <Table striped data-testid="simulations">
            <Table.Thead>
              <Table.Tr>
                {(["id", "requested_at", "requested_by", "version", "conditions", "status", "rule_check", "report"] as const).map((c) => (
                  <Table.Th key={c}>{t(`randomization.simulations.columns.${c}`)}</Table.Th>
                ))}
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {simulations.map((s) => (
                <Table.Tr key={s.id} data-testid={`sim-row-${s.id}`}>
                  <Table.Td className="edc-num">{s.id}</Table.Td>
                  <Table.Td className="edc-num">{dayjs(s.requested_at).format("YYYY-MM-DD HH:mm")}</Table.Td>
                  <Table.Td>{s.requested_by}</Table.Td>
                  <Table.Td>{s.version}</Table.Td>
                  <Table.Td>
                    {t("randomization.simulations.conditions", {
                      subjects: s.subjects,
                      sites: s.sites,
                      reps: s.reps.toLocaleString(),
                      seed: s.seed,
                    })}
                  </Table.Td>
                  <Table.Td>
                    <Badge color={STATUS_COLORS[s.status]} variant="light" data-testid={`sim-status-${s.id}`}>
                      {t(`randomization.simulations.statuses.${s.status}`)}
                    </Badge>
                    {s.error && (
                      <Text size="xs" c="red" mt={4} maw={360} style={{ whiteSpace: "pre-wrap" }} data-testid={`sim-error-${s.id}`}>
                        {s.error}
                      </Text>
                    )}
                  </Table.Td>
                  <Table.Td>
                    {s.rule_check && (
                      <Badge color={RESULT_COLORS[s.rule_check]} variant="light" data-testid={`sim-rule-${s.id}`}>
                        {t(`randomization.simulations.rule_checks.${s.rule_check}`)}
                      </Badge>
                    )}
                  </Table.Td>
                  <Table.Td>
                    {s.report_url && (
                      <Anchor
                        size="sm"
                        href={s.report_url}
                        target="_blank"
                        rel="noopener noreferrer"
                        data-testid={`sim-report-${s.id}`}
                      >
                        <Group gap={4} wrap="nowrap">
                          {t("randomization.simulations.open_report")}
                          <IconExternalLink size={14} />
                        </Group>
                      </Anchor>
                    )}
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Card>
      )}
    </>
  )
}
