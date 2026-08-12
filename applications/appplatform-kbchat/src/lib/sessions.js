import { randomUUID } from 'node:crypto'
import { mintBrowserToken } from './salesforce.js'

/** @type {Map<string, { id: string, knowledgeBaseUuid: string, sfUsername: string, history: any[], createdAt: number, updatedAt: number }>} */
const sessions = new Map()

const MAX_HISTORY_ITEMS = 40
const TTL_MS = 1000 * 60 * 60 * 2

function gc() {
  const now = Date.now()
  for (const [id, s] of sessions) {
    if (now - s.updatedAt > TTL_MS) sessions.delete(id)
  }
}

export function createSession({ knowledgeBaseUuid, sfUsername }) {
  gc()
  const id = randomUUID()
  const session = {
    id,
    knowledgeBaseUuid,
    sfUsername: sfUsername || '',
    /** OpenAI Agents SDK AgentInputItem[] carried across turns. */
    history: [],
    createdAt: Date.now(),
    updatedAt: Date.now(),
  }
  sessions.set(id, session)
  const browserToken = mintBrowserToken(id)
  const publicBaseUrl = (process.env.PUBLIC_BASE_URL || '').replace(/\/$/, '')
  return {
    sessionId: id,
    browserToken,
    publicBaseUrl,
    knowledgeBaseUuid,
  }
}

export function getSession(sessionId) {
  gc()
  const s = sessions.get(sessionId)
  if (!s) return null
  s.updatedAt = Date.now()
  return s
}

/** Replace session history from an Agents SDK run result (keeps a rolling window). */
export function replaceHistory(session, history) {
  const next = Array.isArray(history) ? history : []
  session.history = next.length > MAX_HISTORY_ITEMS ? next.slice(-MAX_HISTORY_ITEMS) : next
  session.updatedAt = Date.now()
}
