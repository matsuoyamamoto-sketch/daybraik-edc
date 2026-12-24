// 割付の欄（DS-09 12 章。ユーザーの決定 14: 割付の Visit のカードの中、決定 15: 確認のダイアログだけ）。
// 割付前は前提条件と因子の値・水準、割付後は割付番号・割付日・割付時の因子。群は非盲検試験だけ（盲検試験では props に来ない）。
// 割付前の前提条件と因子の表は 1 つの折りたたみに入れ、いつもたたんで開く。たたんでも × と ✓ の数を出す（2026-12-13 のユーザーの選択）。
// 割付後も割付の内容（割付番号・割付日・割り付けた人・群・割付時の因子）を同じ形でたたみ、「割り付ける」のボタンの所に「割付済み」を出す。
// 割り付けたら自動で閉じる（2026-12-15 のユーザーの指示）。緊急キーオープンのボタンと開示の記録は、たたまずに出す。
// 群ごとの割付（DS-09 決定 22）では症例の割付の名前を出し、割付のない群の症例には「割付なし」と決まった群を出す。
// 同じ症例の再割付（決定 23）は段ごとの欄。2 段目からの次の段は、対象でない・2 つ以上に当たるときはその旨だけ（理由と前の段の群は出さない）
import { Link, usePage } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Collapse, Divider, Group, List, SimpleGrid, Stack, Table, Text, ThemeIcon, UnstyledButton } from "@mantine/core"
import {
  IconAlertTriangle,
  IconArrowsShuffle,
  IconCheck,
  IconChevronDown,
  IconChevronRight,
  IconInfoCircle,
  IconKey,
  IconX,
} from "@tabler/icons-react"
import dayjs from "dayjs"
import { useEffect, useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import type { RandomizationFactor, RandomizationInfo, SubjectInfo } from "@/types/data_capture"
import EmergencyUnblindDialog from "./EmergencyUnblindDialog"

function FactorTable({ factors, testId }: { factors: RandomizationFactor[]; testId: string }) {
  const t = useT()
  if (factors.length === 0) return null
  return (
    <Table withTableBorder verticalSpacing={4} fz="sm" data-testid={testId}>
      <Table.Thead>
        <Table.Tr>
          <Table.Th>{t("randomization.card.factor")}</Table.Th>
          <Table.Th>{t("randomization.card.value")}</Table.Th>
          <Table.Th>{t("randomization.card.level")}</Table.Th>
        </Table.Tr>
      </Table.Thead>
      <Table.Tbody>
        {factors.map((f) => (
          <Table.Tr key={f.item}>
            <Table.Td>{f.label}</Table.Td>
            <Table.Td className="edc-num">{f.value ?? "-"}</Table.Td>
            <Table.Td className="edc-num">{f.level ?? "-"}</Table.Td>
          </Table.Tr>
        ))}
      </Table.Tbody>
    </Table>
  )
}

function Labeled({ label, value }: { label: string; value: string }) {
  return (
    <div>
      <Text size="xs" c="dimmed">
        {label}
      </Text>
      <Text className="edc-num" size="sm">
        {value}
      </Text>
    </div>
  )
}

export default function RandomizationPanel({
  rand,
  subject,
  firstReauth,
  showError = true,
}: {
  rand: RandomizationInfo
  subject: SubjectInfo
  firstReauth: boolean
  // 割付の誤りを出す欄（段ごとの欄では最後の段だけ）
  showError?: boolean
}) {
  const t = useT()
  const { errors } = usePage().props
  const [confirm, setConfirm] = useState(false)
  const { sending: busy, post } = useSending()
  const [unblind, setUnblind] = useState(false)
  const [openChecks, setOpenChecks] = useState(false)
  const a = rand.allocation
  // 割り付けたら（割付番号が変わったら）たたむ。Inertia は同じ画面の部品を残すため、開いたまま割り付けても閉じる
  useEffect(() => setOpenChecks(false), [a?.allocation_no])
  const r = rand.readiness
  const ng = r ? r.checks.filter((c) => !c.ok).length : 0
  const ok = r ? r.checks.length - ng : 0

  const allocate = () => {
    post(rand.urls.allocate, {}, {
      preserveScroll: true,
      onFinish: () => setConfirm(false),
    })
  }

  return (
    <Stack gap="xs" data-testid="randomization">
      <Divider my={4} />
      <Group gap="xs">
        <IconArrowsShuffle size={18} />
        <Text fw={700}>{rand.stage > 1 ? t("randomization.card.title_stage", { stage: rand.stage }) : t("randomization.card.title")}</Text>
        {rand.design && (
          <Badge variant="light" color="navy" size="sm" data-testid="randomization-design">
            {rand.design}
          </Badge>
        )}
        {rand.method && (
          <Badge variant="light" color="gray" size="sm">
            {rand.method}
          </Badge>
        )}
      </Group>
      {rand.unrandomized && (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />} data-testid="randomization-none">
          <Text size="sm">{t("randomization.card.no_randomization", { cohort: rand.cohort ?? "-" })}</Text>
          <Text size="sm" c="dimmed">
            {rand.unrandomized.fixed_arm
              ? t("randomization.card.fixed_arm", { arm: rand.unrandomized.fixed_arm })
              : t("randomization.card.no_fixed_arm")}
          </Text>
        </Alert>
      )}
      {rand.target && (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />} data-testid={`randomization-${rand.target.kind}`}>
          <Text size="sm">{t(`randomization.card.${rand.target.kind}`, { stage: rand.stage })}</Text>
        </Alert>
      )}
      {errors?.randomize && showError && (
        <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} data-testid="randomize-error">
          {errors.randomize}
        </Alert>
      )}

      {a ? (
        <>
          <UnstyledButton onClick={() => setOpenChecks((v) => !v)} aria-expanded={openChecks} data-testid="randomization-details-toggle">
            <Group gap={6} wrap="nowrap">
              {openChecks ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
              <Text size="sm" fw={600}>
                {t("randomization.card.details")}
              </Text>
            </Group>
          </UnstyledButton>
          <Collapse expanded={openChecks}>
            <Stack gap="xs" data-testid="randomization-details">
              <SimpleGrid cols={2} spacing="xs">
                <Labeled label={t("randomization.card.allocation_no")} value={a.allocation_no} />
                <Labeled label={t("randomization.card.allocated_on")} value={a.allocated_on} />
                <Labeled label={t("randomization.card.allocated_by")} value={`${a.allocated_by}${t("common.paren", { text: dayjs(a.allocated_at).format("YYYY-MM-DD HH:mm") })}`} />
                {rand.arm && <Labeled label={t("randomization.card.arm")} value={`${rand.arm.code} ${rand.arm.name}`} />}
              </SimpleGrid>
              <Text size="xs" c="dimmed">
                {t("randomization.card.factors")}
              </Text>
              <FactorTable factors={a.factors} testId="randomization-factors" />
            </Stack>
          </Collapse>
          <Group justify="space-between" wrap="nowrap">
            <Text size="xs" c="dimmed" className="edc-num" data-testid="randomization-summary">
              {t("randomization.card.allocated_summary", { no: a.allocation_no, on: a.allocated_on })}
            </Text>
            <Badge color="teal" variant="light" size="lg" leftSection={<IconCheck size={14} />} data-testid="randomization-done">
              {t("randomization.card.allocated")}
            </Badge>
          </Group>
          {rand.unblindings.length > 0 && (
            <Alert color="orange" variant="light" icon={<IconKey size={18} />} title={t("randomization.card.unblindings")} data-testid="unblindings">
              <List size="sm">
                {rand.unblindings.map((u) => (
                  <List.Item key={u.at}>
                    {t("randomization.unblind.record", { at: dayjs(u.at).format("YYYY-MM-DD HH:mm"), by: u.by, reason: u.reason })}
                  </List.Item>
                ))}
              </List>
            </Alert>
          )}
          {rand.can.unblind && (
            <Group justify="flex-end" gap="xs">
              {/* 再割付の試験は、すべての段を開示することを添える（DS-09 決定 23） */}
              {rand.multi_stage && (
                <Text size="xs" c="dimmed" data-testid="unblind-all-note">
                  {t("randomization.card.unblind_all")}
                </Text>
              )}
              <Button color="red" variant="outline" size="xs" leftSection={<IconKey size={14} />} onClick={() => setUnblind(true)} data-testid="unblind-open">
                {t("randomization.card.unblind")}
              </Button>
            </Group>
          )}
        </>
      ) : (
        r && (
          <>
            <UnstyledButton onClick={() => setOpenChecks((v) => !v)} aria-expanded={openChecks} data-testid="randomization-checks-toggle">
              <Group gap={6} wrap="nowrap">
                {openChecks ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
                <Text size="sm" fw={600}>
                  {t("randomization.card.readiness")}
                </Text>
                {ng > 0 ? (
                  <>
                    <Badge color="red" variant="light" size="sm" leftSection={<IconX size={12} />} data-testid="randomization-checks-ng">
                      {ng}
                    </Badge>
                    <Badge color="teal" variant="light" size="sm" leftSection={<IconCheck size={12} />} data-testid="randomization-checks-ok">
                      {ok}
                    </Badge>
                  </>
                ) : (
                  <Badge color="teal" variant="light" size="sm" leftSection={<IconCheck size={12} />} data-testid="randomization-checks-all-ok">
                    {t("randomization.card.all_ok")}
                  </Badge>
                )}
              </Group>
            </UnstyledButton>
            <Collapse expanded={openChecks}>
              <Stack gap="xs">
                <Stack gap={4} data-testid="randomization-checks">
                  {r.checks.map((c, i) => (
                    <Group key={`${c.key}-${i}`} gap="xs" wrap="nowrap" align="flex-start">
                      <ThemeIcon size="sm" radius="xl" variant="light" color={c.ok ? "teal" : "red"}>
                        {c.ok ? <IconCheck size={12} /> : <IconX size={12} />}
                      </ThemeIcon>
                      <Text size="sm" c={c.ok ? undefined : "red.8"}>
                        {c.label}
                        {c.href && !c.ok && (
                          <>
                            {" "}
                            <Anchor component={Link} href={c.href} size="sm">
                              {t("randomization.card.open_form")}
                            </Anchor>
                          </>
                        )}
                      </Text>
                    </Group>
                  ))}
                </Stack>
                <FactorTable factors={r.factors} testId="randomization-factor-values" />
              </Stack>
            </Collapse>
            {rand.can.allocate ? (
              <Group justify="space-between" wrap="nowrap">
                <Text size="xs" c="dimmed">
                  {r.ready ? t("randomization.card.ready") : t("randomization.card.not_ready")}
                </Text>
                <Button color="navy" size="xs" leftSection={<IconArrowsShuffle size={14} />} disabled={!r.ready} onClick={() => setConfirm(true)} data-testid="randomize-open">
                  {t("randomization.card.allocate")}
                </Button>
              </Group>
            ) : (
              !subject.is_test && (
                <Text size="xs" c="dimmed">
                  <IconInfoCircle size={12} /> {t("randomization.card.no_permission")}
                </Text>
              )
            )}
          </>
        )
      )}

      <ConfirmModal
        opened={confirm}
        onClose={() => setConfirm(false)}
        title={t("randomization.confirm.title")}
        cancelLabel={t("randomization.confirm.cancel")}
        okLabel={t("randomization.confirm.submit")}
        okColor="navy"
        loading={busy}
        onOk={allocate}
        okTestId="randomize-submit"
      >
        <Text>{t("randomization.confirm.body", { subject_no: subject.subject_no })}</Text>
        {r && <FactorTable factors={r.factors} testId="randomize-confirm-factors" />}
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
          {t("randomization.confirm.irreversible")}
        </Alert>
      </ConfirmModal>

      {a && rand.can.unblind && (
        <EmergencyUnblindDialog
          opened={unblind}
          onClose={() => setUnblind(false)}
          url={rand.urls.unblind}
          subjectNo={subject.subject_no}
          allocationNo={a.allocation_no}
          firstReauth={firstReauth}
        />
      )}
    </Stack>
  )
}
