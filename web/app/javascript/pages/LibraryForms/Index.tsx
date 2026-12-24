// CRF ライブラリの一覧（DS-03 10 章）。管理者は状態で絞り、登録する。構築の担当は承認済みだけを見る
import { Link } from "@inertiajs/react"
import { Anchor, Badge, Button, Card, Group, Stack, Table, Text } from "@mantine/core"
import { IconPlus } from "@tabler/icons-react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

export const LIBRARY_COLORS: Record<string, string> = { draft: "yellow", approved: "teal", rejected: "red", retired: "gray" }

type Option = { value: string; label: string }
type FormRow = {
  id: number
  form_oid: string
  version: number
  name: string
  status: string
  status_code: string
  registered_at: string
  url: string
}
type Props = { forms: FormRow[]; status: string | null; manager: boolean; statuses: Option[] | null; urls: { index: string; new: string | null } }

export default function LibraryFormsIndex({ forms, status, statuses, urls }: Props) {
  const t = useT()
  return (
    <Stack gap="md">
      <PageHeader
        title={t("library.title")}
        description={t("library.intro")}
        actions={
          urls.new && (
            <Button component={Link} href={urls.new} leftSection={<IconPlus size={16} />}>
              {t("library.new_link")}
            </Button>
          )
        }
      />
      {statuses && (
        <Group gap="xs" data-testid="status-filter">
          <Text size="sm" c="dimmed">
            {t("library.filter")}
          </Text>
          {[{ value: "", label: t("library.all") }, ...statuses].map((s) => (
            <Button
              key={s.value}
              component={Link}
              href={s.value ? `${urls.index}?status=${s.value}` : urls.index}
              size="xs"
              variant={(status ?? "") === s.value ? "filled" : "default"}
            >
              {s.label}
            </Button>
          ))}
        </Group>
      )}
      <Card withBorder padding={0}>
        {forms.length === 0 ? (
          <EmptyState>
            {t("library.none")}
          </EmptyState>
        ) : (
          <Table highlightOnHover verticalSpacing="sm" horizontalSpacing="md" data-testid="library-forms">
            <Table.Thead>
              <Table.Tr>
                <Table.Th w={160}>{t("library.form_oid")}</Table.Th>
                <Table.Th w={70}>{t("library.version")}</Table.Th>
                <Table.Th>{t("library.name")}</Table.Th>
                <Table.Th w={130}>{t("library.status")}</Table.Th>
                <Table.Th w={170}>{t("library.registered_at")}</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {forms.map((f) => (
                <Table.Tr key={f.id}>
                  <Table.Td>
                    <Anchor component={Link} href={f.url} fw={600}>
                      {f.form_oid}
                    </Anchor>
                  </Table.Td>
                  <Table.Td>{f.version}</Table.Td>
                  <Table.Td>{f.name}</Table.Td>
                  <Table.Td>
                    <Badge variant="light" color={LIBRARY_COLORS[f.status_code]}>
                      {f.status}
                    </Badge>
                  </Table.Td>
                  <Table.Td>{f.registered_at}</Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        )}
      </Card>
    </Stack>
  )
}
