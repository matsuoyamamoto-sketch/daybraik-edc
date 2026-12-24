// エミュレータの前の中継。エミュレータは、ほかのサイトから移ってきたブラウザの要求（Sec-Fetch-Site: cross-site）を 403 で断る（本物の S3 には
// ない制限）。画面のダウンロードのボタンが本物と同じように動くよう、署名付き URL の GET だけ、その見出しを外して渡す。ほかはそのまま渡す
//   node aws_proxy.mjs <聞くポート> <エミュレータのポート> <鍵> <証明書> <エミュレータの CA>
import { readFileSync } from "node:fs"
import https from "node:https"

const [port, upstream, key, cert, ca] = process.argv.slice(2)
const agent = new https.Agent({ keepAlive: true, ca: readFileSync(ca) })
https
  .createServer({ key: readFileSync(key), cert: readFileSync(cert) }, (req, res) => {
    const headers = { ...req.headers }
    delete headers.expect // 100-continue はここで答え済み
    if (req.method === "GET" && /[?&]X-Amz-Signature=/.test(req.url)) for (const k of Object.keys(headers)) if (/^(sec-fetch-|origin$|referer$)/.test(k)) delete headers[k]
    const out = https.request({ host: "127.0.0.1", port: upstream, method: req.method, path: req.url, headers, agent }, (r) => {
      res.writeHead(r.statusCode, r.rawHeaders)
      r.pipe(res)
    })
    out.on("error", () => (res.headersSent ? res.destroy() : res.writeHead(502).end()))
    req.pipe(out)
  })
  .listen(Number(port), "127.0.0.1")
