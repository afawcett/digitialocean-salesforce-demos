import express from 'express'
import { listReadyDocuments } from './lib/kbchat.js'
import { createSession, getSession } from './lib/sessions.js'
import { verifyBrowserToken } from './lib/salesforce.js'
import { runAgentTurn } from './services/agent.js'

const app = express()
const port = Number(process.env.PORT || 8080)

app.use(express.json({ limit: '1mb' }))

// Browser (LWC) streaming needs CORS to Salesforce Lightning origins.
app.use((req, res, next) => {
  const origin = req.get('Origin') || ''
  let allowed = !origin || /localhost/i.test(origin)
  if (origin) {
    try {
      const host = new URL(origin).host
      allowed =
        /\.lightning\.force\.com$/i.test(host) ||
        /\.my\.site\.com$/i.test(host) ||
        /\.salesforce\.com$/i.test(host) ||
        /\.salesforce\.app$/i.test(host) ||
        /localhost/i.test(host)
    } catch {
      allowed = false
    }
  }
  if (allowed && origin) {
    res.setHeader('Access-Control-Allow-Origin', origin)
    res.setHeader('Vary', 'Origin')
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization, X-Chat-Secret')
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
  }
  if (req.method === 'OPTIONS') {
    return res.status(204).end()
  }
  return next()
})

app.use((req, res, next) => {
  const start = Date.now()
  res.on('finish', () => {
    console.log(`${req.method} ${req.path} ${res.statusCode} ${Date.now() - start}ms`)
  })
  next()
})

function requireChatSecret(req, res, next) {
  const expected = process.env.CHAT_SHARED_SECRET
  if (!expected) {
    return res.status(500).json({ error: 'CHAT_SHARED_SECRET is not configured' })
  }
  const provided = req.get('X-Chat-Secret') || ''
  if (provided !== expected) {
    return res.status(401).json({ error: 'Unauthorized' })
  }
  return next()
}

function requireBrowserAuth(req, res, next) {
  const sessionId = req.params.sessionId
  const auth = req.get('Authorization') || ''
  const token = auth.startsWith('Bearer ') ? auth.slice(7) : ''
  if (!verifyBrowserToken(token, sessionId)) {
    return res.status(401).json({ error: 'Invalid or expired browser token' })
  }
  const session = getSession(sessionId)
  if (!session) {
    return res.status(404).json({ error: 'Session not found' })
  }
  req.agentSession = session
  return next()
}

/**
 * @openapi
 * /health:
 *   get:
 *     operationId: health
 *     summary: Health check
 *     tags:
 *       - System
 *     responses:
 *       '200':
 *         description: Service is up
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 ok:
 *                   type: boolean
 *                 service:
 *                   type: string
 *                 agent:
 *                   type: boolean
 */
app.get('/health', (_req, res) => {
  res.json({ ok: true, service: 'sf-kb-app-chat', agent: true })
})

/**
 * @openapi
 * /v1/documents:
 *   get:
 *     operationId: listDocuments
 *     summary: List ready documents
 *     description: Returns ready Knowledge Bases tagged for the Salesforce Document Q&A app. Auth via Named Credential custom header X-Chat-Secret.
 *     tags:
 *       - Salesforce
 *     x-salesforce-external-service: true
 *     responses:
 *       '200':
 *         description: Document list
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/DocumentsResponse'
 */

/**
 * @openapi
 * components:
 *   schemas:
 *     DocumentItem:
 *       type: object
 *       properties:
 *         id:
 *           type: string
 *         title:
 *           type: string
 *         knowledgeBaseName:
 *           type: string
 *         createdAt:
 *           type: string
 *         createdAtLabel:
 *           type: string
 *         statusKey:
 *           type: string
 *         statusLabel:
 *           type: string
 *         isReady:
 *           type: boolean
 *     DocumentsResponse:
 *       type: object
 *       properties:
 *         documents:
 *           type: array
 *           items:
 *             $ref: '#/components/schemas/DocumentItem'
 *     CreateSessionRequest:
 *       type: object
 *       required:
 *         - knowledgeBaseUuid
 *       properties:
 *         knowledgeBaseUuid:
 *           type: string
 *     CreateSessionResponse:
 *       type: object
 *       properties:
 *         sessionId:
 *           type: string
 *         browserToken:
 *           type: string
 *         publicBaseUrl:
 *           type: string
 *         knowledgeBaseUuid:
 *           type: string
 *     ChatRequest:
 *       type: object
 *       required:
 *         - message
 *       properties:
 *         message:
 *           type: string
 *         model:
 *           type: string
 */
app.get('/v1/documents', requireChatSecret, async (_req, res) => {
  try {
    const documents = await listReadyDocuments()
    res.json({ documents })
  } catch (err) {
    console.error('list documents failed', err)
    res.status(err.status || 500).json({
      error: err.message || 'Failed to list documents',
      detail: err.detail || undefined,
    })
  }
})

/**
 * @openapi
 * /v1/sessions:
 *   post:
 *     operationId: createSession
 *     summary: Create agent chat session
 *     description: Creates a short-lived App Platform agent session and returns a browserToken for SSE chat from the LWC. Auth via Named Credential custom header X-Chat-Secret. JWT subject for SOQL tools comes from inbound X-Salesforce-Username (Named Credential {!$User.Username}).
 *     tags:
 *       - Salesforce
 *     x-salesforce-external-service: true
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             $ref: '#/components/schemas/CreateSessionRequest'
 *     responses:
 *       '200':
 *         description: Session credentials for browser streaming
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/CreateSessionResponse'
 */
app.post('/v1/sessions', requireChatSecret, async (req, res) => {
  try {
    const { knowledgeBaseUuid } = req.body || {}
    if (!knowledgeBaseUuid) {
      return res.status(400).json({ error: 'knowledgeBaseUuid is required' })
    }
    // Same pattern as Functions: Named Credential formula {!$User.Username}
    const sfUsername = req.get('x-salesforce-username')
    if (!sfUsername) {
      return res.status(400).json({
        error: 'Missing X-Salesforce-Username header (Named Credential {!$User.Username})',
      })
    }
    const created = createSession({
      knowledgeBaseUuid,
      sfUsername,
    })
    if (!created.publicBaseUrl) {
      // Fall back to request host when PUBLIC_BASE_URL unset.
      created.publicBaseUrl = `${req.protocol}://${req.get('host')}`
    }
    console.log(`session created ${created.sessionId} kb=${knowledgeBaseUuid}`)
    res.json(created)
  } catch (err) {
    console.error('create session failed', err)
    res.status(500).json({ error: err.message || 'Failed to create session' })
  }
})

/**
 * @openapi
 * /v1/sessions/{sessionId}/chat:
 *   post:
 *     operationId: chat
 *     summary: Stream an agent chat turn (browser SSE)
 *     description: Browser-direct SSE agent turn authenticated with the short-lived browserToken from createSession. Not imported into Salesforce External Services.
 *     tags:
 *       - Agent
 *     parameters:
 *       - name: sessionId
 *         in: path
 *         required: true
 *         schema:
 *           type: string
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             $ref: '#/components/schemas/ChatRequest'
 *     responses:
 *       '200':
 *         description: text/event-stream of status, tool_*, token, done, and error events
 */
app.post('/v1/sessions/:sessionId/chat', requireBrowserAuth, async (req, res) => {
  const session = req.agentSession
  const message = String(req.body?.message || '').trim()
  const model = req.body?.model
  if (!message) {
    return res.status(400).json({ error: 'message is required' })
  }

  res.setHeader('Content-Type', 'text/event-stream; charset=utf-8')
  res.setHeader('Cache-Control', 'no-cache, no-transform')
  res.setHeader('Connection', 'keep-alive')
  res.flushHeaders?.()

  try {
    await runAgentTurn({ session, userMessage: message, model, res })
  } catch (err) {
    console.error('agent turn failed', err)
    try {
      res.write(`event: error\ndata: ${JSON.stringify({ message: err.message || 'Agent failed' })}\n\n`)
    } catch {
      // ignore
    }
  } finally {
    res.end()
  }
})

app.listen(port, () => {
  console.log(`sf-kb-app-chat listening on :${port}`)
})
