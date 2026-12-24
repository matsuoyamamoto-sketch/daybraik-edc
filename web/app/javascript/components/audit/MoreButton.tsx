// 一覧の下の「さらに 100 件を読む」と件数
import { Alert, Button, Group, Text } from "@mantine/core"
import { useT } from "@/lib/i18n"

type Props = { shown: number; hasMore: boolean; loading: boolean; failed: boolean; onMore: () => void }

export default function MoreButton({ shown, hasMore, loading, failed, onMore }: Props) {
  const t = useT()
  return (
    <Group justify="space-between" px="md" py="sm">
      <Text size="sm" c="dimmed" data-testid="audit-shown">
        {t("audit.trail.shown", { n: shown })}
      </Text>
      {failed && (
        <Alert color="red" variant="light" py={4}>
          {t("audit.trail.load_failed")}
        </Alert>
      )}
      {hasMore && (
        <Button variant="default" size="xs" onClick={onMore} loading={loading} data-testid="audit-more">
          {t("audit.trail.more")}
        </Button>
      )}
    </Group>
  )
}
