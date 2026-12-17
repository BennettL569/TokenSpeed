// TokenSpeed: reports DeepSeek Harness's output speed to the TokenSpeed menu bar app on this Mac.
// Sends counts, a model name, session ids and the working folder's name. Never text.

// TokenSpeed writes these two lines when it installs the plugin.
const ENDPOINT = "http://127.0.0.1:47391/v1/events"
const TOKEN = "TOKENSPEED_TOKEN"

const INTERVAL = 200
const BACKOFF = 5000
// The desktop app runs its engine from this file; everything else was started in a terminal.
const surface = /dsh-desktop-host[\\/]lib[\\/]index\.js$/.test(process.argv[1] ?? "") ? "desktop" : "cli"

let quietUntil = 0

function post(event) {
  const now = Date.now()
  if (now < quietUntil && event.event === "progress") return
  // Not awaited: the agent must not wait for a speed meter.
  fetch(ENDPOINT, {
    method: "POST",
    headers: { "content-type": "application/json", "x-tokenspeed-token": TOKEN },
    body: JSON.stringify({ tool: "deepseek", surface, pid: process.pid, at: now, ...event }),
    signal: AbortSignal.timeout(1000),
  }).then((reply) => { quietUntil = reply.ok ? 0 : Date.now() + BACKOFF }, () => { quietUntil = Date.now() + BACKOFF })
}

function count(text, into) {
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i)
    if ((c >= 0x2e80 && c <= 0x9fff) || (c >= 0xac00 && c <= 0xd7af) || (c >= 0xf900 && c <= 0xfaff) || c >= 0xff00) into.cjk++
    else into.latin++
  }
}

export const name = "tokenspeed"

export function apply(ctx) {
  /** Subagents run in sessions of their own; their speed belongs to the session they work for. */
  const roots = new Map()
  const attempts = new Map()
  const questions = new Map()

  const rootOf = (session) => {
    let root = roots.get(session.id)
    if (!root) {
      const { origin, parentSession } = session.header
      root = origin === "subagent" && parentSession ? roots.get(parentSession) ?? parentSession : session.id
      roots.set(session.id, root)
    }
    return root
  }
  const where = (session) => ({ session: rootOf(session), folder: session.header.cwd?.split("/").pop() || undefined })
  /** A bug in here must never reach the agent. */
  const listen = (event, handle) => ctx.on(event, (...args) => { try { handle(...args) } catch {} })

  listen("agent/status", ({ agent, status }) => {
    if (rootOf(agent.session) === agent.session.id) post({ event: status === "running" ? "busy" : "idle", ...where(agent.session) })
  })
  listen("session/disposed", (session) => { roots.delete(session.id) })

  listen("agent/assistant-stream", ({ agent, frame }) => {
    const now = Date.now()
    if (frame.type === "start") {
      const choice = agent.model.current()
      const attempt = {
        ids: { ...where(agent.session), stream: agent.session.id, model: choice?.model, started: now },
        // DeepSeek shows its thinking in full. Others may show a summary, which says nothing about the tokens behind it.
        showsAll: /deepseek/i.test(`${choice?.provider} ${choice?.model}`), thought: false,
        units: { latin: 0, cjk: 0, tools: 0 }, first: 0, last: 0, wrote: false, end: 0, output: undefined,
      }
      attempts.set(frame.attemptId, attempt)
      post({ event: "start", ...attempt.ids })
      return
    }
    const attempt = attempts.get(frame.attemptId)
    if (!attempt) return
    const { ids, units } = attempt
    if (frame.type === "end") {
      attempts.delete(frame.attemptId)
      // Until the last thing the model sent; the harness saves the reply before it says it is over.
      const sample = attempt.output && (attempt.showsAll || !attempt.thought) ? { tokens: attempt.output, ...units } : undefined
      post({ event: "end", ...ids, ...units, at: attempt.end || now, first: attempt.first || undefined, output: attempt.output, sample })
      return
    }
    const chunk = frame.chunk
    let thinking = false
    switch (chunk.type) {
      case "reasoning-delta": thinking = attempt.thought = true; count(chunk.text, units); break
      case "text-delta": count(chunk.text, units); break
      case "tool-call-delta": count(chunk.argumentsDelta ?? "", units); break
      case "block-start": if (chunk.blockType === "tool-call") units.tools++; return
      case "usage": attempt.output = chunk.usage.outputTokens; return
      default: return
    }
    const changed = attempt.first === 0 || (!thinking && !attempt.wrote)
    attempt.first ||= now
    attempt.end = now
    if (!thinking) attempt.wrote = true
    if (!changed && now - attempt.last < INTERVAL) return
    attempt.last = now
    post({ event: "progress", ...ids, ...units, first: attempt.first, thinking })
  })

  // Only listens to what the log records about questions; never takes part in answering them.
  listen("session/event", (session, { type, data }) => {
    switch (type) {
      case "approval/asked": post({ event: "ask", ...where(session) }); break
      case "approval/decided": post({ event: "answered", ...where(session) }); break
      case "tool/call":
        if (data.name === "ask_user_question") {
          questions.set(session.id, data.callId)
          post({ event: "ask", ...where(session) })
        }
        break
      case "tool/result":
        if (questions.has(session.id) && questions.get(session.id) === data.message.toolCallId) {
          questions.delete(session.id)
          post({ event: "answered", ...where(session) })
        }
        break
    }
  })
}
