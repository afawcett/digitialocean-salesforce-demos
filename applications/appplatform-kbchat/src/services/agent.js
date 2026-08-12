/**
 * Agent turn over DigitalOcean Serverless Inference via OpenAI Agents SDK.
 * Tools: search_document (KB retrieve), run_soql (Salesforce JWT REST).
 * Streams LWC-facing SSE events on the Express response.
 */
import OpenAI from 'openai'
import {
  Agent,
  run,
  tool,
  setDefaultOpenAIClient,
  setOpenAIAPI,
  setTracingDisabled,
} from '@openai/agents'
import { z } from 'zod'
import { retrieveChunks, buildContext } from '../lib/kbchat.js'
import { runSoql } from '../lib/salesforce.js'
import { replaceHistory } from '../lib/sessions.js'

const INFERENCE_BASE = (process.env.INFERENCE_BASE || 'https://inference.do-ai.run/v1').replace(
  /\/$/,
  ''
)
const DEFAULT_AGENT_MODEL = process.env.AGENT_MODEL || 'mistral-3-14B'

let openaiConfigured = false

function requireEnv(name) {
  const v = process.env[name]
  if (!v) throw new Error(`${name} is required`)
  return v
}

function ensureOpenAIConfigured() {
  if (openaiConfigured) return
  setDefaultOpenAIClient(
    new OpenAI({
      baseURL: INFERENCE_BASE,
      apiKey: requireEnv('DIGITALOCEAN_INFERENCE_KEY'),
    })
  )
  // DO Serverless Inference is Chat Completions compatible (not Responses-first).
  setOpenAIAPI('chat_completions')
  // Avoid exporting traces to api.openai.com from App Platform.
  setTracingDisabled(true)
  openaiConfigured = true
}

function systemPrompt() {
  return (
    'You are a Salesforce Object Reference assistant hosted on DigitalOcean App Platform. ' +
    'The user selected a document (typically the Salesforce Object Reference / Metadata API docs). ' +
    'Workflow: (1) call search_document once when the question needs document facts, ' +
    '(2) call run_soql once when the question needs live org data (you may use both tools in one turn), ' +
    '(3) then answer in plain text with NO further tool calls. ' +
    'Always use the provided tool-calling API — never write tool JSON in your answer text. ' +
    'Never repeat the same tool with the same arguments. ' +
    'After tool results arrive, you MUST produce a final natural-language answer. ' +
    'Do not invent schema or record data. If SOQL fails, explain the error.'
  )
}

/** @typedef {{ knowledgeBaseUuid: string, sfUsername: string }} AgentLocalContext */

const searchDocumentTool = tool({
  name: 'search_document',
  description:
    'Search the selected document knowledge base once for relevant excerpts about an object/field. Do not call again with the same query after you already received results — answer from those excerpts instead.',
  parameters: z.object({
    query: z.string().describe('Natural language search query for the document'),
  }),
  execute: async ({ query }, runContext) => {
    /** @type {AgentLocalContext | undefined} */
    const ctx = runContext?.context
    const knowledgeBaseUuid = ctx?.knowledgeBaseUuid
    if (!knowledgeBaseUuid) return { error: 'knowledgeBaseUuid missing from session' }
    const q = String(query || '').trim()
    if (!q) return { error: 'query is required' }
    const retrieved = await retrieveChunks(knowledgeBaseUuid, q)
    const context = buildContext(retrieved)
    const chunkCount = Array.isArray(retrieved?.results)
      ? retrieved.results.length
      : Number(retrieved?.total_results || 0)
    return {
      chunkCount,
      excerpts: context.slice(0, 12000),
      note: 'Use these excerpts to answer now. Do not call search_document again with the same query.',
    }
  },
})

const runSoqlTool = tool({
  name: 'run_soql',
  description:
    'Run a read-only SOQL SELECT against the connected Salesforce org. Use when the user wants live org data. Only SELECT is allowed. Do not repeat an identical query after you already have results.',
  parameters: z.object({
    soql: z.string().describe('A single SELECT statement, ideally with LIMIT'),
  }),
  execute: async ({ soql }, runContext) => {
    /** @type {AgentLocalContext | undefined} */
    const ctx = runContext?.context
    const q = String(soql || '').trim()
    if (!q) return { error: 'soql is required' }
    try {
      const result = await runSoql(q, ctx?.sfUsername)
      return {
        ...result,
        note: 'Use these records in your final answer. Do not repeat this identical SOQL.',
      }
    } catch (e) {
      return { error: e.message || String(e) }
    }
  },
})

function writeSse(res, event, data) {
  res.write(`event: ${event}\n`)
  res.write(`data: ${JSON.stringify(data)}\n\n`)
}

function parseMaybeJson(value) {
  if (value == null) return {}
  if (typeof value === 'object') return value
  if (typeof value !== 'string') return { value }
  try {
    return JSON.parse(value)
  } catch {
    return { text: value }
  }
}

function toolNameFromItem(item) {
  const raw = item?.rawItem || item || {}
  return raw.name || raw.toolName || 'tool'
}

function toolArgsFromCallItem(item) {
  const raw = item?.rawItem || item || {}
  return parseMaybeJson(raw.arguments ?? raw.args)
}

function toolResultFromOutputItem(item) {
  const raw = item?.rawItem || item || {}
  const out = raw.output
  if (typeof out === 'string') return parseMaybeJson(out)
  if (out && typeof out === 'object') {
    if (typeof out.text === 'string') return parseMaybeJson(out.text)
    if (Array.isArray(out)) {
      const textPart = out.find((p) => p?.type === 'text' || p?.type === 'output_text')
      if (textPart?.text) return parseMaybeJson(textPart.text)
    }
    return out
  }
  return parseMaybeJson(raw.result ?? raw.content)
}

function textDeltaFromEvent(event) {
  if (event?.type !== 'raw_model_stream_event') return ''
  const data = event.data
  // Prefer the SDK-normalized delta only. Chat Completions also emits a parallel
  // raw chunk with the same text; using both duplicates tokens in the LWC.
  if (data?.type === 'output_text_delta' && typeof data.delta === 'string') {
    return data.delta
  }
  return ''
}

/**
 * Run agent turn and stream SSE events on `res`.
 */
export async function runAgentTurn({ session, userMessage, model, res }) {
  ensureOpenAIConfigured()
  const chatModel = model || DEFAULT_AGENT_MODEL

  writeSse(res, 'status', { message: 'Thinking…', model: chatModel })

  const agent = new Agent({
    name: 'Salesforce Document Assistant',
    instructions: systemPrompt(),
    model: chatModel,
    tools: [searchDocumentTool, runSoqlTool],
    modelSettings: {
      temperature: 0.2,
      maxTokens: 2000,
    },
  })

  const prior = Array.isArray(session.history) ? session.history : []
  const input = [...prior, { role: 'user', content: userMessage }]

  /** @type {AgentLocalContext} */
  const context = {
    knowledgeBaseUuid: session.knowledgeBaseUuid,
    sfUsername: session.sfUsername || '',
  }

  const stream = await run(agent, input, {
    stream: true,
    maxTurns: 6,
    context,
  })

  let answer = ''
  try {
    for await (const event of stream) {
      if (event.type === 'run_item_stream_event') {
        if (event.name === 'tool_called') {
          const name = toolNameFromItem(event.item)
          const args = toolArgsFromCallItem(event.item)
          writeSse(res, 'status', { message: `Running ${name}…` })
          writeSse(res, 'tool_start', { name, args })
          continue
        }
        if (event.name === 'tool_output') {
          const name = toolNameFromItem(event.item)
          const result = toolResultFromOutputItem(event.item)
          writeSse(res, 'tool_result', { name, args: toolArgsFromCallItem(event.item), result })
          continue
        }
      }

      const delta = textDeltaFromEvent(event)
      if (delta) {
        answer += delta
        writeSse(res, 'token', { text: delta })
      }
    }
    await stream.completed
  } catch (e) {
    console.error('agent stream failed', e)
    writeSse(res, 'error', { message: e.message || 'Agent failed' })
    return
  }

  if (Array.isArray(stream.history)) {
    replaceHistory(session, stream.history)
  }

  const finalOutput =
    typeof stream.finalOutput === 'string'
      ? stream.finalOutput
      : stream.finalOutput != null
        ? String(stream.finalOutput)
        : ''

  if (!answer && finalOutput) {
    // Non-streaming fallback path (some models buffer until the end).
    for (const piece of finalOutput.match(/.{1,40}/gs) || [finalOutput]) {
      writeSse(res, 'token', { text: piece })
    }
    answer = finalOutput
  }

  if (!answer) {
    writeSse(res, 'error', { message: 'Model returned an empty response' })
    return
  }

  writeSse(res, 'done', {
    sessionId: session.id,
    model: chatModel,
    answer,
  })
}
