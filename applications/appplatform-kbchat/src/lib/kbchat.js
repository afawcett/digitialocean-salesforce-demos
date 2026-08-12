/**
 * DigitalOcean Knowledge Base list + retrieve helpers for the App Platform agent.
 */

const PLATFORM_API_BASE = process.env.PLATFORM_API_BASE || 'https://api.digitalocean.com'
const KB_RETRIEVE_BASE = process.env.KB_RETRIEVE_BASE || 'https://kbaas.do-ai.run'
const APP_TAG = process.env.APP_TAG || 'sf-file-chat'
const DEFAULT_NUM_RESULTS = 12
const DEFAULT_ALPHA = 0.35

function requireEnv(name) {
  const v = process.env[name]
  if (!v) {
    throw new Error(`${name} is required`)
  }
  return v
}

async function platformFetch(path, { method = 'GET', body } = {}) {
  const token = requireEnv('DIGITALOCEAN_API_TOKEN')
  const res = await fetch(`${PLATFORM_API_BASE}${path}`, {
    method,
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: 'application/json',
      ...(body ? { 'Content-Type': 'application/json' } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  })
  const text = await res.text()
  let json
  try {
    json = text ? JSON.parse(text) : {}
  } catch {
    json = { raw: text }
  }
  if (!res.ok) {
    const err = new Error(`Platform API ${method} ${path} failed HTTP ${res.status}`)
    err.status = res.status
    err.detail = json
    throw err
  }
  return json
}

function isAppKnowledgeBase(kb) {
  const name = kb?.name || ''
  if (name.startsWith('sf-kb-')) {
    return true
  }
  const tags = Array.isArray(kb?.tags) ? kb.tags.map(String) : []
  return tags.includes(APP_TAG) || tags.includes('apex-kb') || tags.includes('blog-sf-and-do')
}

function indexingFromKb(kb) {
  const job = kb?.last_indexing_job || {}
  const js = String(job.status || '')
  const isComplete = js.includes('COMPLETED') || js.includes('SUCCESS')
  const isFailed = js.includes('FAILED') || js.includes('CANCEL')
  return { isComplete, isFailed, isPreparing: !isComplete && !isFailed }
}

function formatCreatedAt(iso) {
  if (!iso) return ''
  const normalized = String(iso).replace('T', ' ').replace('Z', ' UTC')
  return normalized.length >= 16 ? `${normalized.slice(0, 16)} UTC` : normalized
}

async function resolveOriginalFileName(kbUuid, fallback) {
  try {
    const res = await platformFetch(`/v2/gen-ai/knowledge_bases/${kbUuid}/data_sources`)
    const sources = res.knowledge_base_data_sources || []
    const fileDs = sources[0]?.file_upload_data_source
    if (fileDs?.original_file_name) {
      return fileDs.original_file_name
    }
  } catch {
    // Fall back to KB name.
  }
  return fallback
}

export async function listReadyDocuments() {
  const res = await platformFetch('/v2/gen-ai/knowledge_bases?per_page=100')
  const kbs = res.knowledge_bases || []
  const docs = []
  for (const kb of kbs) {
    if (!isAppKnowledgeBase(kb)) continue
    const status = indexingFromKb(kb)
    if (!status.isComplete) continue
    const title = await resolveOriginalFileName(kb.uuid, kb.name)
    docs.push({
      id: kb.uuid,
      title,
      knowledgeBaseName: kb.name,
      createdAt: kb.created_at || '',
      createdAtLabel: formatCreatedAt(kb.created_at),
      statusKey: 'ready',
      statusLabel: 'Ready',
      isReady: true,
    })
  }
  docs.sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt)))
  return docs
}

export async function retrieveChunks(knowledgeBaseUuid, question) {
  const token = requireEnv('DIGITALOCEAN_API_TOKEN')
  const res = await fetch(`${KB_RETRIEVE_BASE}/v1/${knowledgeBaseUuid}/retrieve`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: 'application/json',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      query: question,
      num_results: DEFAULT_NUM_RESULTS,
      alpha: DEFAULT_ALPHA,
    }),
  })
  const json = await res.json().catch(() => ({}))
  if (!res.ok) {
    const err = new Error(`KB retrieve failed HTTP ${res.status}`)
    err.status = res.status
    err.detail = json
    throw err
  }
  return json
}

export function buildContext(retrieveJson) {
  const results = retrieveJson?.results || []
  if (!results.length) {
    return '(no matching document text found)'
  }
  return results
    .map((row) => {
      const text = row?.text_content || row?.text || row?.content || ''
      const page = row?.metadata?.page_number
      const itemName = row?.metadata?.item_name || row?.metadata?.filename
      let header = null
      if (page != null) header = `[Page ${page}]`
      else if (itemName) header = `[Source: ${itemName}]`
      return header ? `${header}\n${text}` : text
    })
    .join('\n\n------\n\n')
}
