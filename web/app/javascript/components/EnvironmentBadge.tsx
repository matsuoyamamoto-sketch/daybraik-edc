// ヘッダーの環境の印（開発・UAT。本番環境では出さない）。段階 24-2: オレンジの塗りから、ネイビーの帯に馴染むオレンジの枠と字に
// （本番と見分ける印は残す）。非盲検の画面の濃いオレンジの帯の上では白の枠と字
import { Badge } from "@mantine/core"
import type { Translate } from "@/lib/i18n"

export default function EnvironmentBadge({ environment, t, onOrange = false }: { environment: string; t: Translate; onOrange?: boolean }) {
  return (
    <Badge variant="outline" color={onOrange ? "white" : "orange.4"} data-testid="environment">
      {t(`environment.${environment}`)}
    </Badge>
  )
}
