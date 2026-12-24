// 監査証跡の画面（Trail・AccessLog・Plans）の絞り込みを URL の問い合わせにするとき、未指定と空の条件を外す
export const clean = (f: Record<string, string | undefined>) =>
  Object.fromEntries(Object.entries(f).filter(([, v]) => v !== undefined && v !== "")) as Record<string, string>
