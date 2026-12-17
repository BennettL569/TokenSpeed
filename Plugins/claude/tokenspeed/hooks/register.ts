import type { Register } from 'claude-code'

// TokenSpeed writes these two lines when it installs the plugin.
const ENDPOINT = 'http://127.0.0.1:47391/v1/events'
const TOKEN = 'TOKENSPEED_TOKEN'

/** Progress is reported at most this often, in milliseconds. */
const INTERVAL = 200
/** After a failed report (the app is closed), stay quiet this long. */
const BACKOFF = 5000
/**
 * Claude Code finishes open requests before it exits, so one that nobody answers would hold it up.
 * The app answers in a few milliseconds.
 */
const REQUEST = {
  method: 'POST', headers: { 'content-type': 'application/json', 'x-tokenspeed-token': TOKEN }, timeoutMs: 1000,
}

let quietUntil = 0

/** CJK characters take about three times as many tokens as Latin letters, so they are counted apart. */
function count(text: string, into: { latin: number; cjk: number }) {
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i)
    if ((c >= 0x2e80 && c <= 0x9fff) || (c >= 0xac00 && c <= 0xd7af) || (c >= 0xf900 && c <= 0xfaff) || c >= 0xff00) into.cjk++
    else into.latin++
  }
}

export const register: Register = on => {
  on('turn.step', async function* ($, e, next) {
    const session = $.session.id()
    const folder = $.session.cwd().then(path => path.split('/').pop())
    const stream = `${e.agentId ?? 'main'}`
    const started = Date.now()
    const units = { latin: 0, cjk: 0, tools: 0 }
    let first = 0
    let thought = false
    let last = 0

    // Never awaited, and every failure is dropped: the reply must not wait for a speed meter.
    const report = (event: 'start' | 'progress' | 'end', extra: object = {}) => {
      const at = Date.now()
      if (at < quietUntil && event === 'progress') return
      void (async () => {
        const body = JSON.stringify({
          tool: 'claude', session: await session, folder: await folder,
          stream, event, model: e.model, at, started, ...units, ...extra,
        })
        const reply = await $.http.fetch(ENDPOINT, { ...REQUEST, body })
        quietUntil = reply.status < 400 ? 0 : Date.now() + BACKOFF
      })().catch(() => { quietUntil = Date.now() + BACKOFF })
    }

    report('start')
    const response = next(e)
    for await (const chunk of response) {
      if (chunk.kind !== 'engine' && chunk.kind !== 'stop') {
        const isFirst = first === 0
        if (isFirst) first = Date.now()
        let phaseChanged = isFirst
        if (chunk.kind === 'thinking') {
          // What shows of it, if anything, is a short summary: no measure of how fast Claude thinks.
          thought = true
        } else {
          phaseChanged ||= units.latin + units.cjk + units.tools === 0
          if (chunk.kind === 'text') count(chunk.text, units)
          else if (chunk.kind === 'input') count(chunk.json, units)
          else if (chunk.kind === 'tool') units.tools++
        }
        const now = Date.now()
        if (phaseChanged || now - last >= INTERVAL) {
          last = now
          report('progress', { first, thinking: chunk.kind === 'thinking' })
        }
      }
      yield chunk
    }
    const result = await response.result
    const output = result.usage?.output_tokens
    // The count includes the thinking, so only a reply without any tells what its text was worth.
    report('end', { first: first || undefined, output, sample: thought || !output ? undefined : { tokens: output, ...units } })
    return result
  })

  // `claude -p` runs may not be listed anywhere, so the app learns here that one is over.
  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined) {
      const at = Date.now()
      void $.session.id()
        .then(session => $.http.fetch(ENDPOINT, { ...REQUEST, body: JSON.stringify({ tool: 'claude', session, event: 'idle', at }) }))
        .catch(() => {})
    }
    return next(e)
  })
}
