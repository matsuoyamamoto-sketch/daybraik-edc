// 運用の確認で使うメールの受け口（外へは送らない）。STARTTLS と認証を求め、届いたメールを 1 通 1 ファイルで置く
//   node smtp_sink.mjs <ポート> <鍵> <証明書> <置き場所>
import { mkdirSync, readFileSync, writeFileSync } from "node:fs"
import net from "node:net"
import tls from "node:tls"

const [port, key, cert, dir] = process.argv.slice(2)
mkdirSync(dir, { recursive: true })
const secureContext = tls.createSecureContext({ key: readFileSync(key), cert: readFileSync(cert) })
let n = 0

function talk(socket, secure) {
  let buf = ""
  let data = null
  let authed = false
  const say = (s) => socket.write(`${s}\r\n`)
  socket.on("error", () => {})
  const onData = (chunk) => {
    buf += chunk.toString("latin1")
    let i
    while ((i = buf.indexOf("\r\n")) >= 0) {
      const line = buf.slice(0, i)
      buf = buf.slice(i + 2)
      if (data) {
        if (line === ".") {
          const name = `${String(Date.now())}_${String(++n).padStart(4, "0")}.eml`
          writeFileSync(`${dir}/${name}`, Buffer.from(data.join("\r\n"), "latin1"))
          data = null
          say("250 OK")
        } else data.push(line.startsWith("..") ? line.slice(1) : line)
        continue
      }
      const cmd = line.split(" ")[0].toUpperCase()
      if (cmd === "EHLO") socket.write(secure ? "250-sink\r\n250 AUTH PLAIN\r\n" : "250-sink\r\n250 STARTTLS\r\n")
      else if (cmd === "STARTTLS" && !secure) {
        say("220 Ready")
        socket.removeListener("data", onData)
        talk(new tls.TLSSocket(socket, { isServer: true, secureContext }), true)
        return
      } else if (cmd === "AUTH" && secure) {
        authed = true
        say("235 OK")
      } else if (cmd === "QUIT") {
        say("221 Bye")
        socket.end()
      } else if (!authed) say("530 Authentication required")
      else if (cmd === "DATA") {
        data = []
        say("354 Go")
      } else say("250 OK")
    }
  }
  socket.on("data", onData)
}

net.createServer((s) => { s.write("220 sink\r\n"); talk(s, false) }).listen(Number(port), "127.0.0.1")
