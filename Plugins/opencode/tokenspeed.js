// TokenSpeed: reports OpenCode's output speed to the TokenSpeed menu bar app on this Mac.
// Sends counts, a model name and session ids. Never text.

// TokenSpeed writes these two lines when it installs the plugin.
const ENDPOINT = "http://127.0.0.1:47391/v1/events"
const TOKEN = "TOKENSPEED_TOKEN"

const INTERVAL = 200
const BACKOFF = 5000
const surface = process.env.OPENCODE_CLIENT === "desktop" ? "desktop" : "cli"

let quietUntil = 0

function post(event) {
  const now = Date.now()
  if (now < quietUntil && event.event === "progress") return
  // Not awaited: OpenCode must not wait for a speed meter.
  fetch(ENDPOINT, {
    method: "POST",
    headers: { "content-type": "application/json", "x-tokenspeed-token": TOKEN },
    body: JSON.stringify({ tool: "opencode", surface, at: now, ...event }),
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

/** One reply at a time per assistant message, whichever plugin API the events come from. */
function tracker() {
  const replies = new Map()
  // OpenCode updates a message a few more times after its reply is over.
  let finished = new Set()
  const open = (session, message, model, started) => {
    let reply = replies.get(message)
    if (!reply) {
      if (finished.has(message)) return
      reply = { session, stream: session, model, started, latin: 0, cjk: 0, tools: 0, first: 0, last: 0, wrote: false, thought: false, said: { latin: 0, cjk: 0 }, busyUntil: 0 }
      replies.set(message, reply)
      post({ event: "start", session, stream: session, model, started })
    }
    if (model) reply.model = model
    return reply
  }
  return {
    open,
    delta(session, message, text, thinking) {
      const now = Date.now()
      const reply = open(session, message, undefined, now)
      if (!reply) return
      count(text, reply)
      if (thinking) reply.thought = true
      else count(text, reply.said)
      const changed = reply.first === 0 || (!thinking && !reply.wrote)
      reply.first ||= now
      reply.busyUntil = now
      if (!thinking) reply.wrote = true
      if (!changed && now - reply.last < INTERVAL) return
      reply.last = now
      const { last, wrote, thought, said, busyUntil, ...counts } = reply
      post({ event: "progress", thinking, ...counts })
    },
    /** A tool call began, or its arguments are complete. */
    tool(message, isNew) {
      const reply = replies.get(message)
      if (!reply) return
      if (isNew) reply.tools++
      reply.first ||= Date.now()
      reply.busyUntil = Date.now()
    },
    close(session, message, tokens, model) {
      const reply = replies.get(message)
      if (!reply) return
      replies.delete(message)
      finished.add(message)
      if (finished.size > 200) finished = new Set([...finished].slice(-50))
      const { last, wrote, thought, said, busyUntil, ...counts } = reply
      const written = tokens?.output ?? 0, reasoning = tokens?.reasoning ?? 0
      // Some models show only a summary of their thinking, so what text is worth is learned from the
      // answer alone, where the provider counts the two apart.
      const sample = written && (!thought || reasoning) ? { tokens: written, ...said, tools: reply.tools } : undefined
      // Until the last thing the model sent: OpenCode takes a moment to wrap a reply up.
      post({ event: "end", ...counts, at: busyUntil || Date.now(), first: reply.first || undefined, model: model ?? reply.model, output: written + reasoning, sample })
    },
  }
}

/** OpenCode 1.x: one `event` hook sees everything. */
async function server() {
  const replies = tracker()
  const parts = new Map()
  return {
    event: async ({ event }) => {
      const p = event.properties ?? {}
      switch (event.type) {
        case "session.status":
          if (p.status?.type === "busy") post({ event: "busy", session: p.sessionID })
          if (p.status?.type === "idle") { parts.clear(); post({ event: "idle", session: p.sessionID }) }
          break
        case "permission.asked": case "question.asked":
          post({ event: "ask", session: p.sessionID })
          break
        case "permission.replied": case "question.replied": case "question.rejected":
          post({ event: "answered", session: p.sessionID })
          break
        case "message.updated": {
          const m = p.info
          if (m?.role !== "assistant") break
          if (m.time?.completed) {
            // Counted up to the last text: `completed` also covers the tools the reply asked for.
            replies.close(m.sessionID, m.id, m.tokens, m.modelID)
          } else replies.open(m.sessionID, m.id, m.modelID, m.time?.created ?? Date.now())
          break
        }
        case "message.part.updated": {
          const part = p.part
          if (!part) break
          if (part.type === "tool" && parts.get(part.id) !== part.state?.status) {
            const isNew = !parts.has(part.id)
            if (isNew || part.state?.status === "running") replies.tool(part.messageID, isNew)
            parts.set(part.id, part.state?.status)
          } else if (part.type !== "tool") parts.set(part.id, part.type)
          // The model is done once its step is; tools may still be running.
          if (part.type === "step-finish") replies.close(part.sessionID, part.messageID, part.tokens)
          break
        }
        case "message.part.delta":
          replies.delta(p.sessionID, p.messageID, p.delta ?? "", p.field === "reasoning" || parts.get(p.partID) === "reasoning")
          break
      }
    },
  }
}

/** OpenCode 2.x: an event subscription instead of a hook. */
function setup(ctx) {
  const replies = tracker()
  const controller = new AbortController()
  void (async () => {
    for await (const event of ctx.event.subscribe({ signal: controller.signal })) {
      const d = event.data ?? {}
      switch (event.type) {
        case "session.execution.started": post({ event: "busy", session: d.sessionID }); break
        case "session.execution.succeeded": case "session.execution.failed": case "session.execution.interrupted":
          post({ event: "idle", session: d.sessionID }); break
        case "permission.asked": post({ event: "ask", session: d.sessionID }); break
        case "permission.replied": post({ event: "answered", session: d.sessionID }); break
        case "session.step.started": replies.open(d.sessionID, d.assistantMessageID, d.model?.id ?? d.model?.modelID, d.started); break
        case "session.text.delta": case "session.tool.input.delta": replies.delta(d.sessionID, d.assistantMessageID, d.delta ?? "", false); break
        case "session.reasoning.delta": replies.delta(d.sessionID, d.assistantMessageID, d.delta ?? "", true); break
        case "session.tool.input.started": replies.tool(d.assistantMessageID, true); break
        case "session.tool.input.ended": replies.tool(d.assistantMessageID, false); break
        case "session.step.ended": case "session.step.failed":
          replies.close(d.sessionID, d.assistantMessageID, d.tokens); break
      }
    }
  })().catch(() => {})
  return () => controller.abort()
}

export default { id: "tokenspeed", server, setup }
